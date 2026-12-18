defmodule Espikning.TestDSpaceDB do
  def collections_options, do: [{"Doctoral", "32ce075e-1967-41fc-9e92-f22e213c15cf"}]
  def set_item_submitter(_item, _eperson), do: {:ok, nil}
  def create_item_handle(_item), do: {:ok, "2077/123"}
end
