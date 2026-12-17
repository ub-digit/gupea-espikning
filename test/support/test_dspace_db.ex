defmodule Espikning.TestDSpaceDB do
  def collections_options, do: [{"Doctoral", "collection|Doctoral"}]
  def set_item_submitter(_item, _eperson), do: {:ok, nil}
  def create_item_handle(_item), do: {:ok, "2077/123"}
end
