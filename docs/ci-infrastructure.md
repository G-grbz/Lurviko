# CI and packaging

## Baseline

The table uses the step timestamps from the GitHub Actions runs listed below. Debian logged its build and tests in one step, so its build and test estimates come from the first Ninja build line, the final application link and the final test report.

| Workflow and run | Dependency installation | Configure | Compile and link | Tests or analysis |
| --- | ---: | ---: | ---: | ---: |
| Arch, 46514736110 | 0:48 | 0:08 | 13:18 | 17:06 |
| Arch, 47540839072 | 0:29 | 0:06 | 8:53 | 13:45 |
| Debian, 47540839072 | 1:06 | 0:06 | about 9:25 | 11:06 before exit |
| CodeQL C++, 46514736256 | 0:32 | included in build | 15:47 including configure | 8:28 |
| CodeQL Python and Actions, 46514736256 | — | — | — | 0:56 |

[Successful baseline](https://github.com/G-grbz/Lurviko/actions/runs/46514736110), [media-change run](https://github.com/G-grbz/Lurviko/actions/runs/47540839072), [CodeQL baseline](https://github.com/G-grbz/Lurviko/actions/runs/46514736256)

Debian spent about 4:30 in Ghostty's Zig build before the application build progressed. It linked Lurviko and completed the QML assertions with 724 passes and two skips. The runner returned 1 after QtSvg reported an oversized buffer during the sidebar icon-size test. A Qt 6.8 raster probe reproduced the warning for the filtered disk icons at small raster sizes. The headings now use a 16-pixel raster floor through the icon transition. The same commit's C++ and script CodeQL jobs completed successfully. [CodeQL run](https://github.com/G-grbz/Lurviko/actions/runs/47540839069)

| Artifact | Dependencies, tools and configure | Compile and link | Package assembly |
| --- | ---: | ---: | ---: |
| Debian package | 0:50 | 5:20 | 0:04 |
| AppImage | 1:10 | 5:24 | 0:46 |
| RPM | 1:14 | 7:54 | 0:11 |
| Arch package | 0:39 | 5:20 | 0:02 |

The release timestamps group dependency installation, Zig setup and CMake configuration together. Clean installation and X11 and Wayland smoke took 1:12 to 1:47 per artifact. The two Debian jobs independently installed essentially the same build dependencies and compiled the same C++ sources. [Release baseline](https://github.com/G-grbz/Lurviko/actions/runs/46469626048)

## Three levels

| Level | Trigger and checks |
| --- | --- |
| Quick | Every branch push and pull request. Run source and packaging contracts, validate Qt and FFmpeg development dependencies, build and link Lurviko, start the binary with isolated desktop state, and run a focused QML smoke suite. Target 3–5 minutes with a warm cache. |
| Integration | Main pushes and pull requests. Use the full base-to-tested-commit diff to select suites. Use the same Arch build as Quick, with a separate Debian 13 build and compatible test variants when there is an affected suite. Target 10–15 minutes for typical changes. |
| Full | Weekly, manual dispatch with Full selected, and a release commit whose main run lacked full coverage. Run the Arch and Debian suites with their platform requirements and the synthetic bitmap-subtitle regression on Arch. |

Targets are for GitHub-hosted runners and depend on cache availability and the selected suites. A cold compiler or engine cache incurs a full build. Step timings and each test's exit status and duration appear in the Actions log.

| Suite | Coverage and dependencies |
| --- | --- |
| Core & File Operations | Security, allocator behavior, indexes, navigation, Git, file operations, archives and vault. Standalone native tests build in private directories. UI harnesses link the application objects from the single completed build. |
| Appearance | Branding, icon providers, desktop appearance and X11/OpenGL visual regressions. OpenGL variants run in Xvfb with Mesa software rendering. |
| Media | Video chapters, metadata, translation, thumbnails, music and PGS playback. The playback and presentation harnesses use generated FFmpeg fixtures and isolated Qt sessions. |
| Desktop Integrations | Terminal, Samba, SFTP and menu integration. Desktop-dependent variants stay on the distributions providing their fixture prerequisites. |
| QML | The complete Qt Quick suite against the application resources and registered native types. It also runs for application source changes because these tests cross component boundaries. |

Tests read the completed build, use private temporary files and desktop settings, and launch private D-Bus sessions where needed. Integration uses two test workers per distribution, with one result and elapsed time per harness. The Arch install/uninstall check runs after the tests because it writes the build's install manifest. Arch covers the environment-specific menu, file permission and appearance cases. Unknown paths, changes to build or test infrastructure, and missing comparison commits select all suites. Topic branch pushes run Quick, and their pull requests run Integration.

## Build and release reuse

- CI restores a bounded C++ compiler cache by architecture and distribution. Only main pushes update the shared caches. The exact-key Ghostty cache contains the static engine archive and headers built with the pinned inputs. A miss rebuilds the engine from the verified sources.
- CodeQL builds the engine before tracing on a cache miss. Its traced build compiles every Lurviko C++ translation unit, including the terminal integration, with the Release preprocessor flags. It also runs the security-extended Python and Actions queries.
- Release checks the exact-commit main and CodeQL results. A main run with successful Full steps on both platforms satisfies the release test gate. Otherwise release invokes Full for the tagged commit. Debian package and AppImage assembly share the dependency installation and CMake work tree. The native package uses bytecode-only QML and AppImage regenerates AOT QML in the same tree. Fedora and Arch build in their own containers. The release gate installs each of the four artifacts and launches it on both X11 and Wayland in a clean runtime container.

## Local commands

```bash
python3 .github/scripts/ci-plan.py --mode integration --base HEAD~1
bash .github/scripts/run-headless-tests.sh --suites quick,smoke
bash .github/scripts/run-headless-tests.sh --suites core,appearance --jobs 2
bash .github/scripts/run-qt68-tests.sh
```

Build into `build/` before running compiled tests. Most harnesses also accept `LURVIKO_TEST_BUILD_DIR`. Use an unprivileged user when reproducing Debian compatibility checks.
