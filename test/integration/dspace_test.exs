defmodule Espikning.DSpaceIntegrationTest do
  use ExUnit.Case, async: false
  alias Espikning.{DSpaceAPI, DSpaceDB, Integration, Repo}
  alias Espikning.DSpaceAPI.Client

  @moduletag :integration
  setup_all do
    {:ok, admin: Integration.verify!()}
  end

  test "service login, EPerson lookup and a missing account", %{admin: admin} do
    assert {:ok, %{"authenticated" => true}} = Client.get("/authn/status")
    email = "existing@example.test"
    assert {:ok, %{"uuid" => uuid}} = DSpaceAPI.find_eperson_by_email(email)
    assert Integration.person(admin, email)["uuid"] == uuid
    assert {:ok, nil} = DSpaceAPI.find_eperson_by_email("#{Ecto.UUID.generate()}@example.test")
  end

  test "invalid administrator credentials are rejected" do
    original = Application.fetch_env!(:espikning, Client)

    on_exit(fn ->
      Application.put_env(:espikning, Client, original)
      :sys.replace_state(Client, fn _ -> nil end)
    end)

    Application.put_env(:espikning, Client, Keyword.put(original, :password, "incorrect"))
    :sys.replace_state(Client, fn _ -> nil end)
    assert {:error, %{stage: :login, status: 401}} = Client.get("/authn/status")
  end

  test "SQL returns only doctoral collections with matching REST identifiers", %{admin: admin} do
    rows = DSpaceDB.list_collections()

    assert Enum.sort(Enum.map(rows, &elem(&1, 3))) ==
             ["Doctoral theses in humanities", "Doctoral theses in medicine"]

    for {_, id, handle, title, parent} <- rows do
      assert parent == "Test University"

      assert %{"name" => ^title, "handle" => ^handle} =
               Integration.get(admin, "/core/collections/#{id}")
    end

    assert Enum.any?(
             Integration.get(admin, "/core/collections")["_embedded"]["collections"],
             &(&1["name"] == "Research reports")
           )
  end

  test "assigning a submitter returns an error when the item does not exist", %{admin: admin} do
    %{"uuid" => student} = Integration.person(admin, "existing@example.test")
    missing_item = Ecto.UUID.generate()

    assert {:error, :set_item_submitter_not_found} =
             DSpaceDB.set_item_submitter(missing_item, student)
  end

  test "SQL transfers ownership and allocates unique early Handles visible to REST", %{
    admin: admin
  } do
    [{_, collection, _, _, _} | _] = DSpaceDB.list_collections()
    student = Integration.person(admin, "existing@example.test")["uuid"]

    handles =
      for _ <- 1..2 do
        assert {:ok, %{"id" => id}} = DSpaceAPI.create_workspace_item(collection)
        path = "/submission/workspaceitems/#{id}"
        assert Integration.get(admin, path <> "/submitter")["email"] == "admin@example.test"
        item = Integration.get(admin, path <> "/item")
        uuid = item["uuid"]
        assert is_nil(item["handle"])
        assert {:ok, _} = DSpaceDB.set_item_submitter(uuid, student)
        assert Integration.get(admin, path <> "/submitter")["uuid"] == student
        assert {:ok, "2077/" <> _ = handle} = DSpaceDB.create_item_handle(uuid)
        assert Integration.get(admin, path <> "/item")["handle"] == handle

        assert %{rows: [[^handle]]} =
                 Repo.query!("SELECT handle FROM handle WHERE resource_id = $1", [
                   Ecto.UUID.dump!(uuid)
                 ])

        handle
      end

    assert length(Enum.uniq(handles)) == 2
  end
end
