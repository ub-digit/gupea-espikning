defmodule Espikning.Integration do
  @moduledoc """
  Independent REST fixtures and observations for the disposable DSpace instance.
  All requests use fixed loopback addresses, including when following up on IDs.
  """
  alias Espikning.Repo

  @api "http://127.0.0.1:18080/server/api"
  @admin "admin@example.test"
  @titles ["Doctoral theses in medicine", "Doctoral theses in humanities", "Research reports"]

  def verify! do
    "1" = System.get_env("ESPIKNING_INTEGRATION")
    Espikning.DSpaceDB = Espikning.Espikningar.db()
    true = @api == Application.fetch_env!(:espikning, Espikning.DSpaceAPI.Client)[:api_base_url]

    %{rows: [["espikning_test", "espikning_test", uuid]]} =
      Repo.query!(
        "SELECT current_database(), current_user, uuid::text FROM eperson WHERE email = $1",
        [@admin]
      )

    %{"dspaceName" => "GUPEA Espikning Integration Test"} = get([], "")
    admin = login(@admin, "fixture_admin")
    %{"uuid" => ^uuid} = person(admin, @admin)
    admin
  end

  def login(email, password) do
    response = request([], :get, "/security/csrf")
    [csrf] = Req.Response.get_header(response, "dspace-xsrf-token")

    response =
      request(headers(csrf), :post, "/authn/login", form: [user: email, password: password])

    ["Bearer " <> jwt] = Req.Response.get_header(response, "authorization")
    token = List.first(Req.Response.get_header(response, "dspace-xsrf-token"), csrf)
    [{"authorization", "Bearer " <> jwt} | headers(token)]
  end

  defp headers(csrf), do: [{"cookie", "DSPACE-XSRF-COOKIE=" <> csrf}, {"x-xsrf-token", csrf}]

  def request(session, method, path, options \\ []) do
    response =
      Req.request!(
        [
          method: method,
          url: @api <> path,
          headers: session,
          redirect: false,
          retry: false,
          receive_timeout: 30_000
        ] ++ options
      )

    unless response.status in 200..299 do
      raise "#{method} #{path} returned HTTP #{response.status}"
    end

    response
  end

  def status(session, path) do
    Req.get!(@api <> path, headers: session, retry: false, redirect: false).status
  end

  def get(session, path, params \\ []) do
    request(session, :get, path, params: params).body
  end

  def person(admin, email) do
    case request(admin, :get, "/eperson/epersons/search/byEmail", params: [email: email]) do
      %{status: 204} -> nil
      %{status: 200, body: body} -> body
    end
  end

  def policies(admin, user, resource) do
    get(admin, "/authz/resourcepolicies/search/eperson", uuid: user, resource: resource)
    |> get_in(["_embedded", "resourcepolicies"]) || []
  end

  def seed! do
    admin = verify!()
    community = ensure_object(admin, "communities", "Test University", [])

    [medicine | _] =
      for title <- @titles do
        ensure_object(admin, "collections", title, parent: community["uuid"])
      end

    for name <- ["existing", "authorized", "unauthorized"] do
      email = name <> "@example.test"
      student = person(admin, email) || create_student(admin, email)

      if name == "authorized" do
        ensure_access(admin, student["uuid"], medicine["uuid"])
      end
    end

    IO.puts("DSpace integration fixtures ready")
  end

  defp ensure_object(admin, type, title, params) do
    path = "/core/" <> type
    existing = get(admin, path) |> get_in(["_embedded", type]) || []

    Enum.find(existing, &(&1["name"] == title)) ||
      request(admin, :post, path,
        params: params,
        json: %{metadata: %{"dc.title" => [%{value: title}]}}
      ).body
  end

  # Only synthetic accounts used for student-side REST calls need a test password.
  defp create_student(admin, email) do
    request(admin, :post, "/eperson/epersons",
      json: %{
        email: email,
        canLogIn: true,
        password: "fixture_student",
        metadata: %{
          "eperson.firstname" => [%{value: "Test"}],
          "eperson.lastname" => [%{value: "Student"}]
        }
      }
    ).body
  end

  defp ensure_access(admin, user, collection) do
    unless Enum.any?(policies(admin, user, collection), &(&1["action"] == "ADD")) do
      request(admin, :post, "/authz/resourcepolicies",
        params: [resource: collection, eperson: user],
        json: %{name: "Fixture", action: "ADD", policyType: "TYPE_SUBMISSION"}
      )
    end
  end
end
