defmodule Espikning.DSpaceStub do
  import Plug.Conn
  require ExUnit.Assertions
  alias Espikning.DSpaceAPI.Client

  def setup_client(_) do
    old = Application.get_env(:espikning, Client)

    Application.put_env(:espikning, Client,
      api_base_url: "https://example.test/server/api",
      username: "admin",
      password: "private",
      req_options: [plug: {Req.Test, Client}]
    )

    :sys.replace_state(Client, fn _ -> nil end)

    ExUnit.Callbacks.on_exit(fn ->
      :sys.replace_state(Client, fn _ -> nil end)

      if old,
        do: Application.put_env(:espikning, Client, old),
        else: Application.delete_env(:espikning, Client)
    end)

    Req.Test.set_req_test_to_shared()
    Req.Test.verify_on_exit!()
    :ok
  end

  def expect(path, response) do
    Req.Test.expect(Client, fn conn ->
      ExUnit.Assertions.assert(conn.request_path == "/server/api" <> path)
      response.(conn)
    end)
  end

  def csrf(token \\ "initial") do
    expect("/security/csrf", fn conn ->
      conn |> put_resp_header("dspace-xsrf-token", token) |> send_resp(204, "")
    end)
  end

  def login(jwt \\ "jwt") do
    csrf()

    expect("/authn/login", fn conn ->
      conn |> put_resp_header("authorization", "Bearer " <> jwt) |> send_resp(200, "")
    end)
  end
end
