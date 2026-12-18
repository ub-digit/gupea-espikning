defmodule Espikning.SubmissionIntegrationTest do
  use EspikningWeb.ConnCase, async: false
  alias Espikning.{DSpaceDB, Espikningar, Integration, Repo}
  @moduletag :integration

  setup_all do
    admin = Integration.verify!()

    {_, collection, _, _, _} =
      Enum.find(DSpaceDB.list_collections(), &(elem(&1, 3) == "Doctoral theses in medicine"))

    {:ok, admin: admin, collection: collection}
  end

  defp submit(context, email, exists?) do
    params = %{
      collection_uuid: context.collection,
      email: email,
      firstname: "Åsa",
      lastname: "Öberg",
      title: "Göteborg #{Ecto.UUID.generate()}"
    }

    assert {:ok, draft, _path, ^exists?} = Espikningar.create_espikning(params)
    user = Integration.person(context.admin, email)
    assert user["canLogIn"]
    item = Integration.get(context.admin, "/core/items/#{draft.item_uuid}")
    assert item["handle"] == draft.handle
    assert hd(item["metadata"]["dc.title"])["value"] == params.title
    assert hd(item["metadata"]["dc.contributor.author"])["value"] == "Öberg, Åsa"

    assert Integration.get(
             context.admin,
             "/submission/workspaceitems/#{draft.workspace_id}/submitter"
           )["uuid"] == user["uuid"]

    assert [%{"action" => "ADD"}] =
             Integration.policies(context.admin, user["uuid"], context.collection)

    policies = Integration.policies(context.admin, user["uuid"], draft.item_uuid)
    assert Enum.all?(policies, &(&1["policyType"] == "TYPE_SUBMISSION"))

    assert Enum.sort(Enum.map(policies, & &1["action"])) == [
             "ADD",
             "OBSOLETE (DELETE)",
             "READ",
             "REMOVE",
             "WRITE"
           ]

    draft
  end

  test "a non-doctoral collection is rejected before creating an EPerson", context do
    reports =
      Integration.get(context.admin, "/core/collections")["_embedded"]["collections"]
      |> Enum.find(&(&1["name"] == "Research reports"))

    email = "#{Ecto.UUID.generate()}@example.test"

    params = %{
      collection_id: reports["uuid"],
      email: email,
      firstname: "Test",
      lastname: "Student",
      title: "Test"
    }

    page =
      post(context.conn, ~p"/create", %{espikning: params})
      |> html_response(200)
      |> LazyHTML.from_document()

    assert Enum.any?(LazyHTML.query(page, "#espikning_collection_id.select-error"))
    assert is_nil(Integration.person(context.admin, email))
  end

  test "a new account receives ownership without a local password", context do
    email = "#{Ecto.UUID.generate()}@example.test"
    assert is_nil(Integration.person(context.admin, email))
    submit(context, email, false)

    assert %{rows: [[nil]]} =
             Repo.query!("SELECT password FROM eperson WHERE email = $1", [email])
  end

  test "an existing submitter can upload and remove a file", context do
    email = "authorized@example.test"
    draft = submit(context, email, true)
    student = Integration.login(email, "fixture_student")
    path = "/submission/workspaceitems/#{draft.workspace_id}"
    outsider = Integration.login("unauthorized@example.test", "fixture_student")
    assert Integration.status(outsider, path) == 403

    Integration.request(student, :post, path,
      form_multipart: [file: {"test document", filename: "thesis.txt"}]
    )

    assert [_] = Integration.get(student, path)["sections"]["upload"]["files"]

    Integration.request(student, :patch, path,
      json: [%{op: "remove", path: "/sections/upload/files/0"}]
    )

    assert Integration.get(student, path)["sections"]["upload"]["files"] in [nil, []]
  end

  test "a new student receives only the welcome email", context do
    email = "#{Ecto.UUID.generate()}@example.test"
    assert is_nil(Integration.person(context.admin, email))
    assert_welcome_email(context, email)
  end

  test "an existing student receives the Handle shown to staff", context do
    assert_welcome_email(context, "existing@example.test")
  end

  defp assert_welcome_email(context, email) do
    mailbox = Req.new(base_url: "http://127.0.0.1:18025/api/v1", redirect: false)
    previous = messages_for(mailbox, email)
    title = "Integration #{Ecto.UUID.generate()}"

    params = %{
      collection_id: context.collection,
      email: email,
      firstname: "Test",
      lastname: "Student",
      title: title
    }

    page =
      post(context.conn, ~p"/create", %{espikning: params})
      |> html_response(200)
      |> LazyHTML.from_document()

    collection = Integration.get(context.admin, "/core/collections/#{context.collection}")
    label = LazyHTML.text(LazyHTML.query(page, "#collection-name"))
    assert label =~ collection["name"]
    assert label =~ collection["handle"]

    handle = LazyHTML.text(LazyHTML.query(page, "#draft-handle"))
    assert handle =~ ~r{^2077/[0-9]+$}
    refute handle == collection["handle"]

    assert [id] = messages_for(mailbox, email) -- previous
    message = Req.get!(mailbox, url: "/message/" <> id).body
    assert [%{"Address" => ^email}] = message["To"]
    assert message["Text"] =~ title
    assert message["Text"] =~ "hdl.handle.net/" <> handle
    assert message["Text"] =~ "Logga in med ditt GU-konto"
    assert message["Text"] =~ "Log in with your GU account"
  end

  defp messages_for(mailbox, email) do
    response = Req.get!(mailbox, url: "/search", params: [query: "to:" <> email])
    assert response.status == 200
    Enum.map(response.body["messages"], & &1["ID"])
  end
end
