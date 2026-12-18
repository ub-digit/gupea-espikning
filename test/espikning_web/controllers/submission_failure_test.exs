defmodule EspikningWeb.SubmissionFailureTest do
  use EspikningWeb.ConnCase
  import Espikning.DSpaceStub
  import ExUnit.CaptureLog

  @uuid "87cd75c6-40cf-4145-83da-8966f2207d9a"
  @existing_user "cf5847ee-3f29-4207-a8c0-9cb2935b6fe0"
  @new_user "df51c67e-9247-44cb-81eb-2ed8fb98e51d"
  @params %{
    espikning: %{
      collection_id: "32ce075e-1967-41fc-9e92-f22e213c15cf",
      email: "private@example.test",
      firstname: "Private",
      lastname: "Student",
      title: "Secret title"
    }
  }

  setup :setup_client

  setup do
    login()
    old_url = System.get_env("DSPACE_FRONTEND_BASE_URL")
    old_mailer = Application.fetch_env!(:espikning, Espikning.Mailer)
    System.put_env("DSPACE_FRONTEND_BASE_URL", "https://example.test")

    on_exit(fn ->
      if old_url,
        do: System.put_env("DSPACE_FRONTEND_BASE_URL", old_url),
        else: System.delete_env("DSPACE_FRONTEND_BASE_URL")

      Application.put_env(:espikning, Espikning.Mailer, old_mailer)
    end)

    :ok
  end

  defp expect_account(@existing_user) do
    expect("/eperson/epersons/search/byEmail", &Req.Test.json(&1, %{uuid: @existing_user}))
  end

  defp expect_account(@new_user) do
    expect("/eperson/epersons/search/byEmail", &send_resp(&1, 204, ""))

    expect("/eperson/epersons", fn conn ->
      assert conn.method == "POST"
      {:ok, body, conn} = read_body(conn)
      data = Jason.decode!(body)
      assert data["email"] == @params.espikning.email
      assert data["canLogIn"] == true
      assert [%{"value" => "Private"}] = data["metadata"]["eperson.firstname"]
      assert [%{"value" => "Student"}] = data["metadata"]["eperson.lastname"]
      refute Map.has_key?(data, "password")
      Req.Test.json(put_status(conn, 201), %{uuid: @new_user})
    end)
  end

  defp workspace(user \\ @existing_user) do
    expect_account(user)

    expect("/authz/resourcepolicies/search/eperson", fn conn ->
      assert fetch_query_params(conn).query_params["uuid"] == user
      Req.Test.json(conn, %{_embedded: %{resourcepolicies: [%{action: "ADD"}]}})
    end)

    expect("/submission/workspaceitems", &Req.Test.json(&1, %{id: 42}))
  end

  defp populated_draft(user \\ @existing_user) do
    workspace(user)
    expect("/submission/workspaceitems/42/item", &Req.Test.json(&1, %{uuid: @uuid}))
    expect("/core/items/#{@uuid}", &Req.Test.json(&1, %{}))
  end

  defp submit(conn) do
    {body, logs} = with_log(fn -> post(conn, ~p"/create", @params) |> html_response(200) end)

    for private <- ["private@example.test", "Secret title", "sensitive response"] do
      refute logs =~ private
      refute body =~ private
    end

    doc = LazyHTML.from_document(body)
    assert LazyHTML.query(doc, "#submission-failure") |> Enum.any?()
    refute LazyHTML.query(doc, "form") |> Enum.any?()
    doc
  end

  test "lookup denial stops before creation", %{conn: conn} do
    expect("/eperson/epersons/search/byEmail", &send_resp(&1, 403, "sensitive response"))
    doc = submit(conn)
    assert LazyHTML.text(doc) =~ "lookup_eperson"
    assert LazyHTML.text(doc) =~ "HTTP 403"
    refute Enum.any?(LazyHTML.query(doc, "#workspace-id"))
    refute_received {:email, _}
  end

  test "failed EPerson creation stops before creating a draft or sending mail", %{conn: conn} do
    expect("/eperson/epersons/search/byEmail", &send_resp(&1, 204, ""))
    expect("/eperson/epersons", &send_resp(&1, 422, "sensitive response"))
    doc = submit(conn)
    assert LazyHTML.text(doc) =~ "create_eperson"
    assert LazyHTML.text(doc) =~ "HTTP 422"
    refute Enum.any?(LazyHTML.query(doc, "#workspace-id"))
    refute_received {:email, _}
  end

  test "an item read failure preserves the workspace ID", %{conn: conn} do
    workspace()
    expect("/submission/workspaceitems/42/item", &send_resp(&1, 500, "sensitive response"))
    doc = submit(conn)
    assert LazyHTML.text(LazyHTML.query(doc, "#workspace-id")) =~ "42"
    refute Enum.any?(LazyHTML.query(doc, "#item-uuid"))
  end

  test "a failed collection grant identifies ADD before workspace creation", %{conn: conn} do
    expect_account(@existing_user)

    expect(
      "/authz/resourcepolicies/search/eperson",
      &Req.Test.json(&1, %{page: %{totalElements: 0}})
    )

    expect("/authz/resourcepolicies", &send_resp(&1, 403, "sensitive response"))

    doc = submit(conn)
    assert LazyHTML.text(doc) =~ "collection_policy"
    assert LazyHTML.text(LazyHTML.query(doc, "#policy-action")) =~ "ADD"
    refute Enum.any?(LazyHTML.query(doc, "#workspace-id"))
    refute_received {:email, _}
  end

  test "a partial policy failure preserves identifiers and HTTP status", %{conn: conn} do
    populated_draft()
    expect("/authz/resourcepolicies", &Req.Test.json(&1, %{}))
    expect("/authz/resourcepolicies", &send_resp(&1, 403, "sensitive response"))
    doc = submit(conn)
    assert Enum.any?(LazyHTML.query(doc, "#partial-draft"))
    assert LazyHTML.text(LazyHTML.query(doc, "#policy-action")) =~ "READ"
    assert LazyHTML.text(doc) =~ "HTTP 403"
    assert LazyHTML.text(LazyHTML.query(doc, "#item-uuid")) =~ @uuid
    assert LazyHTML.text(LazyHTML.query(doc, "#draft-handle")) =~ "2077/123"
    refute_received {:email, _}
  end

  test "mail failure identifies the completed draft", %{conn: conn} do
    Application.put_env(:espikning, Espikning.Mailer, adapter: Espikning.FailingMailer)
    populated_draft()
    for _ <- 1..5, do: expect("/authz/resourcepolicies", &Req.Test.json(&1, %{}))
    doc = submit(conn)
    assert_received :delivery_attempted
    assert Enum.any?(LazyHTML.query(doc, "#mail-failure"))
    assert LazyHTML.text(LazyHTML.query(doc, "#workspace-id")) =~ "42"
    assert LazyHTML.text(LazyHTML.query(doc, "#item-uuid")) =~ @uuid
    assert LazyHTML.text(LazyHTML.query(doc, "#draft-handle")) =~ "2077/123"
  end

  test "an empty 200 response cannot trigger account creation", %{conn: conn} do
    expect("/eperson/epersons/search/byEmail", &send_resp(&1, 200, ""))
    assert LazyHTML.text(submit(conn)) =~ "invalid_response"
  end

  test "existing students receive one welcome message", %{conn: conn} do
    assert_welcome(conn, @existing_user, true)
  end

  test "new students receive one welcome message without requesting a password", %{conn: conn} do
    assert_welcome(conn, @new_user, false)
  end

  defp assert_welcome(conn, user, exists?) do
    populated_draft(user)
    for _ <- 1..5, do: expect("/authz/resourcepolicies", &Req.Test.json(&1, %{}))
    conn = post(conn, ~p"/create", @params)
    assert conn.assigns.eperson_exists == exists?
    doc = conn |> html_response(200) |> LazyHTML.from_document()
    assert LazyHTML.text(LazyHTML.query(doc, "#collection-name")) == "Doctoral"
    assert LazyHTML.text(doc) =~ "2077/123"
    assert_received {:email, email}
    assert email.text_body =~ "2077/123"
    refute_received {:email, _}
  end

  test "an ambiguous workspace failure is not replayed or presented as safe to repeat", %{
    conn: conn
  } do
    expect_account(@new_user)

    expect(
      "/authz/resourcepolicies/search/eperson",
      &Req.Test.json(&1, %{page: %{totalElements: 0}})
    )

    expect("/authz/resourcepolicies", &Req.Test.json(&1, %{}))
    expect("/submission/workspaceitems", &send_resp(&1, 503, "sensitive response"))

    doc = submit(conn)
    assert LazyHTML.text(doc) =~ "HTTP 503"
    assert LazyHTML.text(doc) =~ "Skapa inte ett nytt utkast"
    refute Enum.any?(LazyHTML.query(doc, "#workspace-id"))
    refute_received {:email, _}
  end
end
