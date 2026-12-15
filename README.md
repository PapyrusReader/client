<div align="center">
  <img width="300" src="/public/img/logo-dark.svg#gh-dark-mode-only" alt="Papyrus">
  <img width="300" src="/public/img/logo-light.svg#gh-light-mode-only" alt="Papyrus">

  <p><strong>A cross-platform book management application</strong></p>

  <p>
    <a href="https://join.slack.com/t/papyrus-crew/shared_invite/zt-4btcyuevl-RVRivB9rreOiri4SQhVxdQ"><img src="https://img.shields.io/badge/Slack-Join%20the%20community-4A154B?logo=slack&logoColor=white" alt="Join the Papyrus community on Slack"/></a>
    <a href="https://github.com/orgs/PapyrusReader/projects/1"><img src="https://img.shields.io/badge/GitHub-Project-blue?logo=github&logoColor=white" alt="GitHub Project"/></a>
    <a href="https://docs.papyrus-reader.com/"><img src="https://img.shields.io/badge/Documentation-darkslateblue?logo=gitbook&logoColor=white" alt="Documentation"/></a>
    <a href="https://app.codecov.io/gh/PapyrusReader/client/branch/development"><img src="https://codecov.io/gh/PapyrusReader/client/branch/development/graph/badge.svg" alt="Coverage"/></a>
    <a href="https://github.com/PapyrusReader/client/tree/master?tab=AGPL-3.0-1-ov-file"><img src="https://img.shields.io/badge/License-AGPL--3.0-blue" alt="License"/></a>
  </p>
</div>

---

Papyrus is an offline-first application for reading and organizing books. Read
EPUB, PDF, MOBI, AZW3, TXT, CBZ and CBR files, organize shelves, browse OPDS
catalogs, keep notes, track goals and reading progress. Sync your books and 
progress across devices or use the app entirely offline.

[Open the web app](https://app.papyrus-reader.com/) /
[Download Papyrus](https://papyrus-reader.com/#downloads)

<div align="center">
  <img src="/public/img/library.png" alt="Papyrus library view" />
</div>

## Contributing

Start with the [contributor guide](CONTRIBUTING.md) to choose an issue, or
[run the app locally](DEVELOPMENT.md#run-the-app) to explore the code.

| Directory | What lives there |
| --- | --- |
| [app](app/) | Flutter client for Android, iOS, macOS, Linux, Windows and web |
| [reader](reader/) | Flutter reading engine and example app |
| [server](server/) | FastAPI, PostgreSQL and PowerSync |
| [docs](docs/) | User manual, specifications and API reference |
| [observability](observability/) | Production HTTPS routing, metrics, logs and alerts |
| [tools](tools/) | Development, CI and release commands |
