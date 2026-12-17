defmodule Espikning.DSpaceAPI.Client do
  @moduledoc """
  Sends DSpace REST requests through a shared service account.

  The GenServer starts without a session and logs in on the first request.
  It keeps the JWT and CSRF token in memory across calls. A 401 triggers
  a fresh login. An explicit CSRF rejection normally requires only a new
  CSRF token. Queued callers reuse the resulting session.

  Endpoints are relative to the configured API base URL. Requests return
  `{:ok, body}`, `{:ok, :no_content}` for HTTP 204, or `{:error, details}`.
  Error details include the stage, kind and HTTP status when available.
  """

  use GenServer

  @doc false
  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil), do: {:ok, nil}

  @doc "Fetches a DSpace resource with optional query parameters."
  def get(endpoint, params \\ []), do: request(:get, endpoint, params, [])

  for method <- [:post, :patch, :put] do
    @doc """
    Sends a #{String.upcase(to_string(method))} request with optional query parameters.

    The default `:json` format encodes the supplied data. Use `:uri_list` to
    send an already formatted `text/uri-list` body.
    """
    def unquote(method)(endpoint, data, params \\ [], format \\ :json) do
      body =
        case format do
          :json -> [json: data]
          :uri_list -> [body: data, headers: [{"content-type", "text/uri-list"}]]
        end

      request(unquote(method), endpoint, params, body)
    end
  end

  defp request(method, endpoint, params, body) do
    # A finite call timeout includes queue time and login. It can expire while
    # the GenServer still goes on to write to DSpace. Wait for the result here
    # and let Req enforce connection and receive timeouts on each HTTP exchange.
    GenServer.call(__MODULE__, [method: method, url: endpoint, params: params] ++ body, :infinity)
  end

  @impl true
  def handle_call(opts, _from, session) do
    config = Application.get_env(:espikning, __MODULE__, [])

    if Enum.all?([:api_base_url, :username, :password], fn key ->
         is_binary(config[key]) and config[key] != ""
       end) do
      {result, session} = execute(config, opts, session, true)
      {:reply, result, session}
    else
      {:reply, error(:login, :configuration), nil}
    end
  end

  # A nil session means we need to log in. Login has its own CSRF retry,
  # independent of the single retry allowed for the original API request.
  defp execute(config, opts, nil, retry?) do
    with {:ok, csrf} <- fetch_csrf(config),
         {:ok, session} <- login(config, csrf, true) do
      execute(config, opts, session, retry?)
    else
      {:error, _} = error -> {error, nil}
    end
  end

  defp execute(config, opts, session, retry?) do
    headers = [{"authorization", "Bearer " <> session.jwt} | csrf_headers(session.csrf)]
    request = Keyword.update(opts, :headers, headers, &(headers ++ &1))

    case send_request(config, request, :request) do
      {:ok, response} ->
        # DSpace can rotate the CSRF token even when it rejects the request.
        refreshed = %{session | csrf: csrf_token(response) || session.csrf}

        cond do
          response.status == 204 ->
            {{:ok, :no_content}, refreshed}

          response.status in 200..299 ->
            {{:ok, response.body}, refreshed}

          response.status == 401 and retry? ->
            execute(config, opts, nil, false)

          response.status == 401 ->
            {error(:request, :unauthenticated, 401), nil}

          csrf_rejected?(response) and retry? ->
            case refresh_csrf(config, response) do
              {:ok, token} -> execute(config, opts, %{session | csrf: token}, false)
              {:error, _} = failure -> {failure, nil}
            end

          true ->
            {http_error(:request, response), refreshed}
        end

      {:error, _} = failure ->
        {failure, session}
    end
  end

  defp fetch_csrf(config) do
    with {:ok, response} <- send_request(config, [method: :get, url: "/security/csrf"], :csrf) do
      cond do
        response.status not in 200..299 -> http_error(:csrf, response)
        token = csrf_token(response) -> {:ok, token}
        true -> error(:csrf, :missing_csrf, response.status)
      end
    end
  end

  defp login(config, csrf, retry?) do
    opts = [
      method: :post,
      url: "/authn/login",
      headers: csrf_headers(csrf),
      form: [user: config[:username], password: config[:password]]
    ]

    with {:ok, response} <- send_request(config, opts, :login) do
      cond do
        csrf_rejected?(response) and retry? ->
          with {:ok, token} <- refresh_csrf(config, response), do: login(config, token, false)

        response.status not in 200..299 ->
          http_error(:login, response)

        true ->
          case Req.Response.get_header(response, "authorization") do
            ["Bearer " <> jwt] ->
              if valid_token?(jwt) do
                {:ok, %{csrf: csrf_token(response) || csrf, jwt: jwt}}
              else
                error(:login, :invalid_bearer, response.status)
              end

            _ ->
              error(:login, :invalid_bearer, response.status)
          end
      end
    end
  end

  # DSpace checks the request header against the cookie. Keep them in sync.
  defp csrf_headers(token) do
    [{"x-xsrf-token", token}, {"cookie", "DSPACE-XSRF-COOKIE=" <> token}]
  end

  defp csrf_token(response) do
    case Req.Response.get_header(response, "dspace-xsrf-token") do
      [token] -> if valid_token?(token), do: token
      _ -> nil
    end
  end

  defp valid_token?(token),
    do: token != "" and not String.contains?(token, [" ", "\t", "\r", "\n", ";"])

  # DSpaceAccessDeniedHandler can rotate the token directly on a CSRF rejection.
  defp refresh_csrf(config, response) do
    case csrf_token(response) do
      nil -> fetch_csrf(config)
      token -> {:ok, token}
    end
  end

  # A 403 alone may indicate insufficient permissions. Only replay a request
  # when DSpace explicitly reports that CSRF validation blocked it.
  defp csrf_rejected?(%{
         status: 403,
         body: %{"message" => "Access is denied. Invalid CSRF token."}
       }),
       do: true

  defp csrf_rejected?(_), do: false

  defp send_request(config, opts, stage) do
    base = Req.new(Keyword.get(config, :req_options, []))

    # A transport failure can occur after DSpace has committed a write.
    # Disable automatic retries so only the explicit rejection paths retry.
    case Req.request(
           base,
           opts ++
             [
               base_url: config[:api_base_url],
               retry: false,
               redirect: false,
               connect_options: [timeout: 100_000],
               receive_timeout: 100_000
             ]
         ) do
      {:ok, response} -> {:ok, response}
      {:error, %Jason.DecodeError{}} -> error(stage, :invalid_response)
      {:error, _} -> error(stage, :transport)
    end
  rescue
    ArgumentError -> error(stage, :configuration)
  end

  defp http_error(stage, response) do
    kind =
      cond do
        csrf_rejected?(response) -> :invalid_csrf
        response.status == 403 -> :forbidden
        response.status == 401 and stage == :login -> :invalid_credentials
        response.status == 401 -> :unauthenticated
        true -> :http
      end

    error(stage, kind, response.status)
  end

  defp error(stage, kind, status \\ nil),
    do: {:error, %{stage: stage, kind: kind, status: status}}
end
