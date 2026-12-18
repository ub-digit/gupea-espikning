defmodule EspikningWeb.PageControllerTest do
  use EspikningWeb.ConnCase

  @collection "32ce075e-1967-41fc-9e92-f22e213c15cf"
  @params %{
    email: "student@example.test",
    firstname: "Test",
    lastname: "Student",
    title: "Test thesis",
    collection_id: @collection,
    collection_name: "Untrusted name"
  }

  test "GET / lists doctoral collections with UUID values", %{conn: conn} do
    document = conn |> get(~p"/") |> html_response(200) |> LazyHTML.from_document()
    option = LazyHTML.query(document, "#espikning_collection_id option[value='#{@collection}']")
    assert LazyHTML.text(option) == "Doctoral"
  end

  test "confirmation derives the label and preserves only the UUID for both actions", %{
    conn: conn
  } do
    doc = post(conn, ~p"/", espikning: @params) |> html_response(200) |> LazyHTML.from_document()
    assert LazyHTML.text(LazyHTML.query(doc, "#collection-name")) == "Doctoral"

    for form <- ["#edit-form", "#create-form"] do
      field = LazyHTML.query(doc, "#{form} input[name='espikning[collection_id]']")
      assert LazyHTML.attribute(field, "value") == [@collection]
      refute Enum.any?(LazyHTML.query(doc, "#{form} input[name='espikning[collection_name]']"))
    end
  end

  test "confirmation and creation both reject malformed, combined and unknown values", %{
    conn: conn
  } do
    for path <- [~p"/", ~p"/create"],
        value <- ["invalid", @collection <> "|Fake", Ecto.UUID.generate(), %{id: @collection}] do
      params = %{@params | collection_id: value}
      doc = post(conn, path, espikning: params) |> html_response(200) |> LazyHTML.from_document()

      assert Enum.any?(
               LazyHTML.query(doc, "#espikning-form #espikning_collection_id.select-error")
             )

      refute Enum.any?(LazyHTML.query(doc, "#create-form"))
      refute_received {:email, _}
    end
  end
end
