defmodule EspikningWeb.SubmissionFailureTest do
  use EspikningWeb.ConnCase
  import Espikning.DSpaceStub
  import ExUnit.CaptureLog

  @uuid "87cd75c6-40cf-4145-83da-8966f2207d9a"
  @params %{
    espikning: %{
      collection_id: "collection|Doctoral",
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

  defp workspace do
    expect(
      "/eperson/epersons/search/byEmail",
      &Req.Test.json(&1, %{uuid: "cf5847ee-3f29-4207-a8c0-9cb2935b6fe0"})
    )

    expect(
      "/authz/resourcepolicies/search/eperson",
      &Req.Test.json(&1, %{_embedded: %{resourcepolicies: [%{action: "ADD"}]}})
    )

    expect("/submission/workspaceitems", &Req.Test.json(&1, %{id: 42}))
  end

  defp populated_draft do
    workspace()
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
  end

  test "an item read failure preserves the workspace ID", %{conn: conn} do
    workspace()
    expect("/submission/workspaceitems/42/item", &send_resp(&1, 500, "sensitive response"))
    doc = submit(conn)
    assert LazyHTML.text(LazyHTML.query(doc, "#workspace-id")) =~ "42"
    refute Enum.any?(LazyHTML.query(doc, "#item-uuid"))
  end

  test "a partial policy failure preserves identifiers and HTTP status", %{conn: conn} do
    populated_draft()
    expect("/authz/resourcepolicies", &Req.Test.json(&1, %{}))
    expect("/authz/resourcepolicies", &send_resp(&1, 403, "sensitive response"))
    doc = submit(conn)
    assert Enum.any?(LazyHTML.query(doc, "#partial-draft"))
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

  test "successful creation still delivers the welcome message once", %{conn: conn} do
    populated_draft()
    for _ <- 1..5, do: expect("/authz/resourcepolicies", &Req.Test.json(&1, %{}))
    doc = post(conn, ~p"/create", @params) |> html_response(200) |> LazyHTML.from_document()
    assert LazyHTML.text(doc) =~ "2077/123"
    assert_received {:email, email}
    assert email.text_body =~ "2077/123"
    refute_received {:email, _}
  end

  test "an ambiguous workspace failure is not replayed or presented as safe to repeat", %{
    conn: conn
  } do
    expect("/eperson/epersons/search/byEmail", &send_resp(&1, 204, ""))

    expect(
      "/eperson/epersons",
      &Req.Test.json(&1, %{uuid: "cf5847ee-3f29-4207-a8c0-9cb2935b6fe0"})
    )

    expect("/eperson/registrations", &send_resp(&1, 204, ""))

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
