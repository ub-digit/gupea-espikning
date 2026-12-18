defmodule EspikningWeb.EspikningController do
  use EspikningWeb, :controller

  import Phoenix.Component, only: [to_form: 1]
  require Logger

  alias Espikning.Espikningar
  alias Espikning.Espikningar.Espikning, as: ES

  alias Espikning.Email
  alias Espikning.Mailer

  def new(conn, params) do
    changeset = Espikningar.change_espikning(%ES{}, Map.get(params, "espikning", %{}))
    render_form(conn, changeset)
  end

  defp render_form(conn, changeset) do
    render(conn, :new,
      collections: Espikningar.db().collections_options(),
      selected_collection: Ecto.Changeset.get_field(changeset, :collection_id),
      form: to_form(changeset)
    )
  end

  defp invalid_collection(conn, params) do
    changeset =
      Espikningar.change_espikning(%ES{}, params)
      |> Ecto.Changeset.add_error(:collection_id, "Välj en samling i listan.")

    render_form(conn, %{changeset | action: :validate})
  end

  def confirm(conn, %{"espikning" => params}) do
    with {:ok, validated} <- Espikningar.validate_espikning(%ES{}, params),
         {:ok, name} <- Espikningar.collection_name(validated.collection_id) do
      form = to_form(Espikningar.change_espikning(validated))
      render(conn, :confirm, form: form, collection_name: name)
    else
      {:error, :invalid_collection} -> invalid_collection(conn, params)
      {:error, changeset} -> render_form(conn, changeset)
    end
  end

  def frontend_url(path) do
    (System.get_env("DSPACE_FRONTEND_BASE_URL") || System.fetch_env!("DSPACE_API_BASE_URL"))
    |> URI.parse()
    |> then(fn uri ->
      %URI{uri | path: path}
    end)
  end

  def create(conn, %{"espikning" => params}) do
    case Espikningar.validate_espikning(%ES{}, params) do
      {:ok, validated} ->
        espikning = %{
          collection_uuid: validated.collection_id,
          email: String.trim(validated.email),
          title: String.trim(validated.title),
          firstname: String.trim(validated.firstname),
          lastname: String.trim(validated.lastname)
        }

        with {:ok, draft, edit_path, exists?} <- Espikningar.create_espikning(espikning),
             :ok <-
               Espikningar.deliver_welcome(draft, fn ->
                 Email.welcome(
                   espikning,
                   draft.handle,
                   frontend_url(edit_path),
                   frontend_url("/mydspace")
                 )
                 |> Mailer.deliver()
               end) do
          render(conn, :create,
            espikning: espikning,
            eperson_exists: exists?,
            collection_name: draft.collection_name,
            handle: draft.handle
          )
        else
          {:error, :invalid_collection} ->
            invalid_collection(conn, params)

          {:error, failure} ->
            Logger.error("Espikning failed #{inspect(failure)}")
            render(conn, :failure, failure: failure, draft: failure.draft)
        end

      {:error, changeset} ->
        render_form(conn, changeset)
    end
  end
end
