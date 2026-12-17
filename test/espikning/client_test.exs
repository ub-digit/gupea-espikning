defmodule Espikning.ClientTest do
  use ExUnit.Case, async: false
  import Plug.Conn
  import Espikning.DSpaceStub
  alias Espikning.DSpaceAPI.Client

  setup :setup_client

  defp check_tokens(conn, csrf, jwt) do
    assert get_req_header(conn, "x-xsrf-token") == [csrf]
    assert get_req_header(conn, "cookie") == ["DSPACE-XSRF-COOKIE=" <> csrf]
    assert get_req_header(conn, "dspace-xsrf-token") == []
    assert get_req_header(conn, "authorization") == jwt
    conn
  end

  defp reject_csrf(conn) do
    conn |> put_status(403) |> Req.Test.json(%{message: "Access is denied. Invalid CSRF token."})
  end

  test "uses only required headers and rotates on login, success and denial" do
    csrf()

    expect("/authn/login", fn conn ->
      assert conn.method == "POST"

      conn
      |> check_tokens("initial", [])
      |> put_resp_header("authorization", "Bearer jwt")
      |> put_resp_header("dspace-xsrf-token", "login")
      |> send_resp(200, "")
    end)

    for {token, next, status} <- [
          {"login", "second", 200},
          {"second", "third", 403},
          {"third", "end", 200}
        ] do
      expect("/resource", fn conn ->
        conn
        |> check_tokens(token, ["Bearer jwt"])
        |> put_resp_header("dspace-xsrf-token", next)
        |> send_resp(status, "private")
      end)
    end

    assert {:ok, _} = Client.get("/resource")
    assert {:error, %{kind: :forbidden, status: 403} = error} = Client.post("/resource", %{})
    refute inspect(error) =~ "private"
    assert {:ok, _} = Client.get("/resource")
  end

  test "a CSRF rejection reuses the supplied token and retries only once" do
    login()

    expect("/write", fn conn ->
      conn |> put_resp_header("dspace-xsrf-token", "fresh") |> reject_csrf()
    end)

    expect("/write", fn conn -> conn |> check_tokens("fresh", ["Bearer jwt"]) |> reject_csrf() end)

    assert {:error, %{kind: :invalid_csrf, status: 403}} = Client.patch("/write", [])
  end

  test "fetches a missing replacement on an explicit CSRF error" do
    login()
    expect("/write", &reject_csrf/1)
    csrf("fresh")

    expect("/write", fn conn ->
      conn |> check_tokens("fresh", ["Bearer jwt"]) |> send_resp(201, "ok")
    end)

    assert {:ok, "ok"} = Client.post("/write", %{})
  end

  test "retries a rejected login CSRF token once" do
    csrf()
    expect("/authn/login", &reject_csrf/1)
    csrf()
    expect("/authn/login", &reject_csrf/1)
    assert {:error, %{stage: :login, kind: :invalid_csrf}} = Client.get("/resource")
  end

  test "a second 401 stops the retry and clears the session" do
    for _ <- 1..2 do
      login()
      expect("/resource", &send_resp(&1, 401, ""))
    end

    assert {:error, %{kind: :unauthenticated}} = Client.get("/resource")
    assert :sys.get_state(Client) == nil
  end

  test "concurrent requests share one initial login and one refresh after expiration" do
    login("old")
    expect("/resource", &send_resp(&1, 401, ""))
    login("new")

    Req.Test.expect(Client, 8, fn conn ->
      conn |> check_tokens("initial", ["Bearer new"]) |> send_resp(200, "ok")
    end)

    results = Task.async_stream(1..8, fn _ -> Client.get("/resource") end, max_concurrency: 8)
    assert Enum.all?(results, &(&1 == {:ok, {:ok, "ok"}}))
  end

  test "missing and malformed headers or bad credentials leave the client alive" do
    pid = Process.whereis(Client)
    expect("/security/csrf", &send_resp(&1, 204, ""))
    assert {:error, %{stage: :csrf, kind: :missing_csrf}} = Client.get("/resource")
    csrf()

    expect("/authn/login", fn conn ->
      conn |> put_resp_header("authorization", "Bearer bad token") |> send_resp(200, "")
    end)

    assert {:error, %{kind: :invalid_bearer}} = Client.get("/resource")
    csrf()
    expect("/authn/login", &send_resp(&1, 401, "sensitive"))

    assert {:error, %{stage: :login, kind: :invalid_credentials, status: 401}} =
             Client.get("/resource")

    assert Process.whereis(Client) == pid
  end

  test "transport errors during authentication and writes are never replayed" do
    pid = Process.whereis(Client)
    timeout = &Req.Test.transport_error(&1, :timeout)
    expect("/security/csrf", timeout)
    assert {:error, %{stage: :csrf, kind: :transport}} = Client.get("/resource")
    csrf()
    expect("/authn/login", timeout)
    assert {:error, %{stage: :login, kind: :transport}} = Client.get("/resource")
    login()
    expect("/write", timeout)
    assert {:error, %{stage: :request, kind: :transport}} = Client.put("/write", %{})
    assert Process.whereis(Client) == pid
  end
end
