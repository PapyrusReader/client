# Contributing to Papyrus

Start with an [open issue](https://github.com/PapyrusReader/client/issues) or ask in
[Discussions](https://github.com/PapyrusReader/client/discussions) if you have an idea
or cannot open an issue. For a first contribution, look for a small, unassigned
task and comment on it so others know you are working on it. For a feature or a
change to a shared API, agree on the scope in the issue first. Report security
problems through the [private reporting process](SECURITY.md).

## Make a change

1. Fork the repository, clone your fork, and branch from current `development`.
   Use one branch for related app, reader, server and documentation changes.
2. Follow the [development guide](DEVELOPMENT.md) for the part you are changing.
   Client and server changes follow the [coding style](CODING_STYLE.md).
3. Run the relevant checks and exercise the behavior you changed. For a UI change,
   include a screenshot or recording when you can. For persistence or sync changes,
   check offline writes and the boundary between guest and signed-in libraries.
4. Open a PR targeting `development`. Use the [shared PR template](https://github.com/PapyrusReader/.github/blob/master/PULL_REQUEST_TEMPLATE.md).
   Link the issue, list the checks you ran, and mention any platform you could not
   verify. Keep release version numbers for the [release promotion](RELEASING.md).

The [project board](https://github.com/orgs/PapyrusReader/projects/1) tracks
requirements and larger tasks. Link the requirement ID when your issue has one.
Maintainers and automated contributors can use the [project workflow](docs/implementation/github-workflow.rst)
for dependencies, claims and acceptance evidence. The `agent/issue-NUMBER`
branches are active task claims.

The [Code of Conduct](CODE_OF_CONDUCT.md) applies to all project spaces.
