defmodule Espikning.DSpaceDB do
  @moduledoc """
  Reads GUPEA collections and updates draft items directly in DSpace's database.
  """

  import Ecto.Query
  alias Espikning.DSpaceDB.Collections
  alias Espikning.Repo

  @resource_type_item 2

  def list_collections() do
    Collections.base_query()
    |> Repo.all()
    |> Enum.map(fn {id, uuid, handle, title, parent_title} -> {id, UUID.binary_to_string!(uuid), handle, title, parent_title} end)
  end

  def collections_options() do
    list_collections()
    |> Enum.map(fn {_id, uuid, handle, title, parent_title} -> {collection_option_text(handle, title, parent_title), "#{uuid}|#{collection_option_text(handle, title, parent_title)}"} end)
    |> Enum.sort()
  end

  # def truncate(<<head :: binary-size(40)>> <> _), do: "#{head}..."
  def truncate(text), do: text

  def collection_option_text(handle, title, _) do
    "#{truncate(title)} (handle: #{handle})"
  end

  @doc """
  Assigns the doctoral student as the draft's submitter.

  DSpace initially records the authenticated service account as the submitter.
  The REST workflow used by Espikning cannot assign a different EPerson, so
  we update the underlying item's `submitter_id` using its UUID.

  Returns `{:error, :set_item_submitter_not_found}` if the item does not exist.
  """
  def set_item_submitter(item_uuid, eperson_uuid) do
    item_uuid = UUID.string_to_binary!(item_uuid)
    eperson_uuid = UUID.string_to_binary!(eperson_uuid)
    result = from(i in "item", where: i.uuid == ^item_uuid)
    |> Repo.update_all(set: [submitter_id: eperson_uuid])
    case result do
      {count, result} when count == 1 -> {:ok, result}
      {0, _result} ->
        {:error, :set_item_submitter_not_found}
      _ ->
        {:error, :set_item_submitter_mutliple_found}
    end
  end

  @doc """
  Allocates a GUPEA Handle for a new draft using DSpace's database sequences.

  The confirmation page and welcome email need the permanent URL before
  publication. GUPEA keeps `identifiers.submission.register` disabled, so
  DSpace normally assigns the Handle at archival. Inserting it here lets
  Espikning reserve it early for doctoral theses only.

  Call once for a newly created item that has no Handle.
  """
  def create_item_handle(item_uuid) do
    Repo.transact(fn ->
      handle_id = from("handle_id_seq", select: fragment("nextval('handle_id_seq')"))
        |> Repo.one!()
      handle_value = from("handle_seq", select: fragment("nextval('handle_seq')"))
        |> Repo.one!()
      handle_string = "2077/#{handle_value}"
      handle = %{
        handle_id: handle_id,
        handle: handle_string,
        resource_type_id: @resource_type_item,
        resource_id: UUID.string_to_binary!(item_uuid)
      }
      Repo.insert_all("handle", [handle])
      {:ok, handle_string}
    end)
  end
end
