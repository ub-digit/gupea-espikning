defmodule EspikningWeb.PageControllerTest do
  use EspikningWeb.ConnCase

  test "GET / lists doctoral collections", %{conn: conn} do
    document = conn |> get(~p"/") |> html_response(200) |> LazyHTML.from_document()

    assert [_] =
             LazyHTML.query(
               document,
               "#espikning_collection_id option[value='collection|Doctoral']"
             )
             |> Enum.to_list()
  end
end
