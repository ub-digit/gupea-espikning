# Espikning

Run `docker/integration/run check` to test against a disposable GUPEA DSpace 10 backend. See the [integration guide](docker/integration/README.md) for prerequisites and commands.

To start your Phoenix server:

* Run `mix setup` to install and setup dependencies
* Start Phoenix endpoint with `mix phx.server` or inside IEx with `iex -S mix phx.server`

Now you can visit [`localhost:4000`](http://localhost:4000) from your browser.

## Host and Docker development

The development Compose override shares the source tree and `mix.lock` with
the host. Docker keeps `/app/_build` and `/app/deps` in named volumes.
Run `mix deps.get` on the host after dependency changes. The development
container fetches its own dependencies at startup.

On a fresh checkout, run `mkdir -p _build deps` as your local user before
starting Docker so the mount points on the host belong to you.

Ready to run in production? Please [check our deployment guides](https://hexdocs.pm/phoenix/deployment.html).

## Learn more

* Official website: https://www.phoenixframework.org/
* Guides: https://hexdocs.pm/phoenix/overview.html
* Docs: https://hexdocs.pm/phoenix
* Forum: https://elixirforum.com/c/phoenix-forum
* Source: https://github.com/phoenixframework/phoenix
