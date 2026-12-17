if System.get_env("ESPIKNING_INTEGRATION") == "1" do
  ExUnit.start(exclude: [:test], include: [:integration])
else
  ExUnit.start(exclude: :integration)
end
