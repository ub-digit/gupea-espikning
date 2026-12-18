# DSpace integration tests

Run from the repository root with Docker Compose v2 or newer, access to the
GUPEA images at `docker.ub.gu.se`, and the project's Elixir dependencies
installed (`mix deps.get`). The runner uses Bash and host Mix. With asdf,
run `asdf install` in the repository root to select the pinned toolchain.

```sh
docker/integration/run check
```

This command creates a disposable Compose project, waits for DSpace, creates
fixtures, runs only the integration tests, and removes that project's containers,
network and volumes on exit, including on test failure. Allow several minutes
for startup. Run one stack at a time because the host ports are fixed.

## Keep a stack for debugging

| Command | Effect |
| --- | --- |
| `docker/integration/run up` | Start the stack and ensure the administrator and fixtures exist. |
| `docker/integration/run test` | Run against the running stack. Append `--trace` for individual test names. |
| `docker/integration/run down` | Remove the containers and network. Retain the database, index and asset volumes. |
| `docker/integration/run reset` | Delete those integration volumes and rebuild the fixtures from scratch. |
| `docker compose -f docker/integration/compose.yml logs dspace solr` | Diagnose startup or indexing failures. |

The REST root is [on port 18080](http://127.0.0.1:18080/server/api).
[Mailpit](http://127.0.0.1:18025) captures mail from DSpace and Espikning.
Inspect mail before stopping the stack. PostgreSQL uses port 15432 and SMTP
uses port 11025. All published ports bind to IPv4 loopback. Solr is reachable
only inside the Compose project. The images use a dedicated bridge network
with normal outbound connectivity. Use synthetic data only.

The development Compose override stores its build and dependency files in
Docker volumes. Host Mix uses the checkout's own `_build` and `deps` directories.

## Initialization and isolation

- The [Compose file](compose.yml) pins the GUPEA backend and Solr releases,
  PostgreSQL 15 and Mailpit. It uses no development network, database dump,
  host data directories or deployment secrets. Credentials are public test
  values. Never reuse them elsewhere.
- DSpace runs database migrations before starting the REST server. A
  short-lived service runs the matching DSpace CLI to create the administrator.
  [The seed script](seed.exs) then uses [independent Req calls](../../test/support/integration.ex)
  to create missing fixtures. If fixtures have been edited, use `reset`.
- The runner enables `ESPIKNING_INTEGRATION=1` for its own test processes.
  The test configuration fixes the database, API and SMTP endpoints locally.
  Before seeding or running a test group, the helper checks the database,
  role, repository name and matching administrator UUID across SQL and REST.
  Normal `mix test` and `mix precommit` exclude integration tests and use the
  existing stubs. Use the runner to select the real services.
- SQL changes are committed so DSpace can see them. Tests run sequentially.
  Repeated runs create additional drafts, Handles and unique student accounts.
  Use `down` before switching to `check`. To remove the persistent test
  data completely, run `docker compose -p gupea-espikning-integration -f docker/integration/compose.yml down -v`.

## Fixtures and coverage

Test University contains Doctoral theses in medicine, Doctoral theses in
humanities and Research reports. The third collection checks that the SQL
filter excludes unrelated collections.

| Account | Role |
| --- | --- |
| `admin@example.test` | Service account created by the CLI |
| `existing@example.test` | Existing student used for the welcome email |
| `authorized@example.test` | Student with a pre-existing collection ADD grant |
| `unauthorized@example.test` | Student denied access to another student's draft |

The [integration tests](../../test/integration) also exercise creation of a new
student with a unique email and no local password. Seeded students have local
test passwords to exercise access control without a GU identity provider.
DSpace's early identifier registration is disabled. The tests compare the
manual Handle and submitter changes with REST, verify metadata and permissions,
upload and remove a file, and compare the welcome email with the staff page.
For both new and existing students, the tests check that Mailpit receives
exactly one new message for the recipient and that it contains the bilingual
GU login instructions and the draft's Handle.

These tests stop at the draft. GU login, frontend links, workflow approval,
archival and public Handle resolution still require staging checks. The
frontend URL in test emails is a placeholder.
