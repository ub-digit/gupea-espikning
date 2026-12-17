defmodule EspikningWeb.EspikningController do
  use EspikningWeb, :controller

  require Logger

  alias Espikning.Espikningar
  alias Espikning.Espikningar.Espikning, as: ES

  alias Espikning.Email
  alias Espikning.Mailer

  def new(conn, params) do
    changeset = Espikningar.change_espikning(%ES{}, Map.get(params, "espikning", %{}))
    collections = Espikningar.db().collections_options()
    render(conn, :new, collections: collections, changeset: changeset)
  end

  def confirm(conn, %{"espikning" => espikning_params}) do
    case Espikningar.validate_espikning(%ES{}, espikning_params) do
      {:ok, _changes} ->
        # Hack
        changeset = Espikningar.change_espikning(%ES{}, espikning_params)

        [_collection_uuid, collection_name] =
          changeset.changes.collection_id |> String.split("|", parts: 2)

        render(
          conn,
          :confirm,
          changeset: changeset,
          collection_name: collection_name
        )

      {:error, changeset} ->
        collections = Espikningar.db().collections_options()
        render(conn, :new, collections: collections, changeset: changeset)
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
        [uuid, collection_name] = String.split(validated.collection_id, "|", parts: 2)

        espikning = %{
          collection_uuid: uuid,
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
            collection_name: collection_name,
            handle: draft.handle
          )
        else
          {:error, failure} ->
            Logger.error("Espikning failed #{inspect(failure)}")
            render(conn, :failure, failure: failure, draft: failure.draft)
        end

      {:error, changeset} ->
        render(conn, :new,
          collections: Espikningar.db().collections_options(),
          changeset: changeset
        )
    end
  end
end
