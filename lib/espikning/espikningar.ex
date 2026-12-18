defmodule Espikning.Espikningar do
  alias Espikning.Espikningar.Espikning, as: ES
  alias Espikning.DSpaceAPI
  alias Espikning.DSpaceDB

  def change_espikning(%ES{} = espikning, attrs \\ %{}) do
    ES.changeset(espikning, attrs)
  end

  def validate_espikning(%ES{} = espikning, attrs) do
    ES.validated_changeset(espikning, attrs)
  end

  def db, do: Application.get_env(:espikning, :dspace_db, DSpaceDB)

  def collection_name(uuid) do
    case List.keyfind(db().collections_options(), uuid, 1) do
      {name, ^uuid} -> {:ok, name}
      nil -> {:error, :invalid_collection}
    end
  end

  def create_espikning(%{collection_uuid: collection} = params) do
    # Recheck eligibility before any writes, even if the form was already confirmed.
    with {:ok, name} <- collection_name(collection),
         {:ok, {eperson, exists?}} <- find_or_create_eperson(params),
         :ok <- ensure_collection_access(eperson, collection),
         {:ok, workspace} <-
           step(:create_workspace, %{}, fn ->
             DSpaceAPI.create_workspace_item(collection)
           end),
         {:ok, id} <- workspace_id(workspace),
         {:ok, draft} <- populate_draft(%{workspace_id: id}, eperson, params) do
      {:ok, Map.put(draft, :collection_name, name), "/submit/#{collection}/#{id}", exists?}
    end
  end

  defp workspace_id(%{"id" => id}) when is_integer(id) and id > 0, do: {:ok, id}

  defp workspace_id(%{"id" => id}) when is_binary(id) do
    case Integer.parse(id) do
      {number, ""} when number > 0 -> {:ok, number}
      _ -> failure(:create_workspace, %{}, :invalid_response)
    end
  end

  defp workspace_id(_), do: failure(:create_workspace, %{}, :invalid_response)

  defp populate_draft(draft, eperson, params) do
    metadata = %{
      "dc.title" => params.title,
      "dc.contributor.author" => "#{params.lastname}, #{params.firstname}"
    }

    with {:ok, item} <-
           step(:get_item, draft, fn ->
             DSpaceAPI.get_workspace_item_item(draft.workspace_id)
           end),
         {:ok, uuid} <- uuid(item, :get_item, draft),
         draft = Map.put(draft, :item_uuid, uuid),
         {:ok, _} <-
           step(:set_submitter, draft, fn -> db().set_item_submitter(uuid, eperson) end),
         {:ok, handle} <- step(:create_handle, draft, fn -> db().create_item_handle(uuid) end),
         draft = Map.put(draft, :handle, handle),
         {:ok, _} <-
           step(:metadata, draft, fn -> DSpaceAPI.set_item_metadata(uuid, metadata, "add") end),
         {:ok, _} <-
           step(:item_policies, draft, fn -> DSpaceAPI.create_eperson_policies(eperson, uuid) end) do
      {:ok, draft}
    end
  end

  defp find_or_create_eperson(params) do
    with {:ok, existing} <-
           step(:lookup_eperson, %{}, fn -> DSpaceAPI.find_eperson_by_email(params.email) end) do
      if existing do
        with {:ok, id} <- uuid(existing, :lookup_eperson, %{}), do: {:ok, {id, true}}
      else
        with {:ok, created} <-
               step(:create_eperson, %{}, fn -> DSpaceAPI.create_eperson(params) end),
             {:ok, id} <- uuid(created, :create_eperson, %{}),
             do: {:ok, {id, false}}
      end
    end
  end

  defp uuid(%{"uuid" => value}, step, draft) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> failure(step, draft, :invalid_response)
    end
  end

  defp uuid(_, step, draft), do: failure(step, draft, :invalid_response)

  defp ensure_collection_access(eperson, collection) do
    with {:ok, policies} <-
           step(:lookup_policies, %{}, fn ->
             DSpaceAPI.search_eperson_policies(eperson, collection)
           end) do
      if Enum.any?(policies, &match?(%{"action" => "ADD"}, &1)) do
        :ok
      else
        with {:ok, _} <-
               step(:collection_policy, %{}, fn ->
                 DSpaceAPI.create_eperson_policy(eperson, collection, "ADD")
               end),
             do: :ok
      end
    end
  end

  def deliver_welcome(draft, deliver) do
    case deliver.() do
      {:ok, _} -> :ok
      _ -> failure(:welcome_email, draft, :delivery_failed)
    end
  rescue
    _ -> failure(:welcome_email, draft, :delivery_failed)
  end

  defp step(name, draft, run) do
    case run.() do
      {:ok, _} = success ->
        success

      {:error, %{stage: _, kind: _, status: _} = reason} ->
        details = Map.take(reason, [:stage, :kind, :status, :policy_action])
        {:error, Map.merge(details, %{step: name, draft: draft})}

      {:error, reason} when is_atom(reason) ->
        failure(name, draft, reason)
    end
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError, Ecto.QueryError] ->
      failure(name, draft, :database)
  end

  defp failure(step, draft, kind) do
    {:error, %{step: step, draft: draft, kind: kind, status: nil, stage: nil}}
  end
end
