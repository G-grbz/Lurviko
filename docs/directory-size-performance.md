# Directory size monitoring and performance validation

Validated on 2 November 2026 with Qt 6.12.0, GCC 16.2.1 and Linux.
These results describe isolated local fixtures, not a benchmark of the user's
entire home directory or of the running desktop application.

## The setting

Everything below describes **All settings → Behavior → Keep folder sizes up to
date**, which is off by default (`FolderSizes/enabled`, QML `FolderSizes`,
`src/foldersizesettings.*`).

While it is off, `DirectorySizeIndex` accepts no work: no warmup, no requests, no
hints from file operations, no comparison when the window regains focus, and the
database is neither opened nor created. The status bar shows no size and Home
cards show no totals. The service's directory watches stay, because the file
lists use the same events; they cost nothing while nothing changes. Properties
measures the chosen items with `src/diskusagescan.*`: several threads read the
tree once, count it like `du`, and keep nothing. Closing the dialog cancels it.
A database from an earlier use of the setting is left in place until **Clear**
beside the setting deletes it (with the setting on, sizes are then collected
anew); when the setting is switched on again its totals are treated as unverified.

On an 8-thread machine with ext4 on NVMe (24 December 2026, 2,660,673 files in
198,694 folders, metadata already cached) the direct scan took 1.4 s against
8.0 s for `du -sx`, with the same byte count. A home folder of 4.9 million files,
too large for the metadata cache, took 7 to 10 s against 56 s.

## Implementation

- `src/directorysizeindex.{h,cpp}` owns the shared demand queue, bounded memory
  snapshots, cancellation, signals and one nonblocking inotify descriptor.
- `src/directorysizestore.cpp` and `src/directorysizestore_p.h` keeps file metadata and recursive
  on-disk totals in SQLite. A serial writer performs scans and applies changes; a
  separate single-worker lane reads cached totals and installs visible watches.
  At most two service workers run concurrently. Direct disk Properties and
  footer requests use this service; their former separate background pool is gone.
- `src/directorywatchsubscription.h` adapts DirectoryModel's existing refresh
  signals to this central watcher. `src/directorymodel.{h,cpp}` no longer installs
  a per-file watch for each displayed item.
- `src/contentindexmodel.{h,cpp}` consumes the same visible-directory events.
  Its recursive watcher installation and recurring media-root checks are removed.
  Existing category scanning and indexing behavior remains separate from size
  calculation; this change does not disable a requested category refresh.
- `src/filemetadata_p.h`, `src/directorysizeworker.cpp` and the store use checked
  statx masks with fstatat fallback and no-follow link behavior.
- `src/filepropertiesmanager.{h,cpp}`, `src/fileoperations.cpp` and
  `src/privatevaultmanager.cpp` share totals and invalidate them using actual
  operation results. Restore from Trash includes its destination; unknown
  external restores and vault changes conservatively invalidate cached totals.
- `qml/components/BrowserPane.qml` and `MillerColumnsView.qml` release hidden
  consumers/watches and retain only visible panel/column demand.
- `src/main.cpp` schedules one initial root-size warmup after the first frame.
  The shared writer fills missing records without requiring navigation.
  `src/storagemodel.*` retains device events and manual refresh without the
  five-second polling timer.
- CMake and the headless runner include the size tests. The added Qt SQL module
  is provided by the existing Qt base dependency; no external service is added.

## Work removed and limits

The first startup fills missing totals beneath `/` in the background, excluding
other mounted and virtual filesystems. Later startups reuse an existing root
total instead of validating every cached file. The service does not restore
thousands of descendant watches. Navigating to a cached directory compares its
cached tree with the disk (see "External changes below the visible directory");
a full file-by-file verification of a large tree requires invalidation or
explicit Refresh. No timer periodically scans size trees while idle.

Directory watches are nonrecursive, shared between owners, limited to 64 requested
paths per owner and 256 distinct paths overall, and removed when no longer needed.
Scanning a tree never installs additional watches. Linux events are processed in
bounded batches, and size changes are coalesced over 200 ms. Queue overflow marks
cached state untrusted and schedules controlled validation for visible readers;
hidden roots are invalidated without being scanned. Unused native events
and disk probes do not create a polling loop.

The memory LRU retains 64 snapshots with a 64 KiB child-subtotal budget per
snapshot, plus bounded queues and 32 Properties source wrappers. File-level records
remain on disk rather than in the GUI cache. The persistent database grows with
the number of indexed filesystem entries; the memory limits are not a disk quota.

Leaving the last reader cancels its queued/running calculation cooperatively.
The next requested location takes priority. Cancelled SQL transactions preserve
pending mutation hints as lazy invalidations; they cannot silently lose a file
operation's update. Generation checks reject obsolete view results.

Mounted volumes keep independent totals. Virtual paths such as `/proc`, `/sys`,
`/dev` and `/run` are excluded. An in-place legacy migration detaches historical
virtual/mounted totals without erasing the independent volume records.

## Measurements

The final isolated size-service run reported:

| Check | Observed result |
| --- | --- |
| 1,001 descendant directories | 1 shared visible watch; 0 after all owners leave |
| Navigate away from a 20,000-file scan | New directory ready in 227 ms |
| Initial 30,000-file scan | 653 ms |
| Shared Properties calculation, 80,001 files | 1,327 ms; 1.1108 process CPU seconds |
| Cached deep child while parent verification runs | 50 ms |
| Grow one known file | 1 file metadata lookup, 0 directory listings |
| 1 second with no events | 0.002246 process CPU seconds, no new size jobs |
| Physical I/O during that idle second | 0 read bytes, 0 write bytes |
| Peak RSS of that isolated test process | 33,668 KiB |

`/proc/self/io` supplies physical read/write counters; cached metadata can still
involve system calls without physical reads. RSS is the test process peak, not
Lurviko's whole-window RAM usage. These are single-run observations and depend
on the machine, filesystem cache and competing work.

The previous code allowed up to 8,192 size-tree watches, an additional recursive
category watcher and per-file model watches. The new fixture demonstrates one
shared directory watch independent of its descendant count. No equivalent
whole-application before/after CPU/RAM/I/O profile was captured, so no percentage
improvement or idle desktop CPU guarantee is claimed. Cache reuse is checked by
asserting no extra recursive listings; a production cache hit/miss ratio has not
been profiled.

A read-only 84-row projection of the real legacy cache reproduced the invalid
142,676.72 GiB root total and reduced the projected root to 544.12 GiB by detaching
virtual and mounted scopes, with zero filesystem listings or file stats. This was
a temporary database test, not a scan or modification of the user's live cache,
and is not a promise of the current root size.

## Verification

The dedicated suite passed all 30 checks. It covers initial scans, 30,000+ files, 1,001 subdirectories,
shared/released watches including symlink aliases, rapid navigation cancellation, cancelled-transaction
hints, persistence/restart, mount/virtual scope migration, lazy volume access,
selection deduplication, hard/symbolic links, replaced directories, duplicate
notifications, changes during scanning, corruption, eviction, event loss and idle
CPU/I/O. Native integration checks cover the footer/Properties UI (including trailing-slash paths) and real KIO
copy/move/overwrite/skip/trash/restore/delete with shared totals.

See `tests/directory-size/directory_size_tests.cpp`,
`tests/properties/properties_integration.cpp`, `tests/index/index_scan.cpp` and
`tests/transfers/file_operations_integration.cpp`. The complete regression command
is `.github/scripts/run-headless-tests.sh`.

All 38 commands in that runner were executed in stages. Initial integration
failures exposed category deletion's dependency on the removed recursive watcher
and a trailing-slash mismatch between Properties and normalized service paths;
both were fixed and their affected tests rerun successfully. Tests that previously
counted every metadata-validation transition as a recursive scan now check actual
directory-listing counters and preserved totals.

Final outcomes:

- Application build and `git diff --check`: passed.
- Dedicated size service: 30 passed, 0 failed, including running-selection
  cancellation and invalidating hidden trees without scanning after event loss.
- Properties/permissions UI: passed, including 80,001 files, persistent cache
  reuse, bounded subtotals, nested invalidation and navigation reattachment.
- KIO copy/move/skip/overwrite/trash/restore/delete, archive drag/drop, category
  selections/deletion, session/history, Miller Columns, search, Git and menus:
  passed. Vault, administrator access, memory and security regressions passed.
- Complete QML suite: 546 passed, 0 failed, 1 skipped. The skip requires an
  optional external music collection fixture.
- Additional native desktop appearance checks passed in software and RHI at
  1x/1.5x scales. Separate QML desktop appearance, RHI tab and RHI music runs
  passed 17, 21 and 12 checks respectively.
- Branding, chapters, TMDB, subtitle formatting/readability/translation quality,
  music presentation, system/folder icons and thumbnail regressions passed.
  Translation quality includes 86 pytest checks.

No unresolved test failure remains from this validation. Physical-device and
whole-application profiling limitations below still apply.

## Limits

- Invisible deep descendants are deliberately not continuously watched. Their
  external changes are picked up when a reader opens or returns to an enclosing
  directory, or when the window regains focus (see the last section); sizes
  changed in place inside a tree of more than 50,000 files remain approximate
  until explicit Refresh. Cached results are not presented as guaranteed
  current when coverage is incomplete.
- Category background monitoring likewise receives visible-directory events;
  changes made exclusively in unmonitored deep directories may require category
  Refresh. Existing initial/category scans are not size-service polling.
- Physical USB HDD unplug/replug, sleeping disks, real SMB/SFTP outages, all
  filesystem types and kernel-blocked network I/O have not been benchmarked.
  Cooperative cancellation cannot interrupt an already blocked kernel syscall.
- Temporary archive extraction observation and Git's own metadata/status watches
  retain their existing bounded lifetimes; they are not recursive size watches.
- Full initial enumeration still consumes CPU and I/O while a requested uncached
  tree is being calculated. The idle result does not describe active scanning.
- The initial validation did not replace or restart the installed application.
  A subsequent deployment check is recorded below. No commit, GitHub push or
  release is part of this work.

## Follow-up: repeated navigation and legacy invalidation

A later running-process observation found one pooled worker using about 87% of
one CPU core while the GUI and render threads were idle. The size database held
6,381,142 entries, and cached ancestors including `/` were marked `needs_verify=1`.
The store interpreted that inherited flag as a request to verify every cached
descendant each time a directory was opened. Kernel profiling/ptrace restrictions
prevented capturing a function-level stack of that process.

Named invalidations now persist the affected paths (at most 8,192) instead of
implicitly requiring a whole-tree verification. On demand, those paths update
the shared totals; an ancestor hint does not enumerate a visible child's siblings.
Legacy invalidation flags retain approximate cached values. Explicit Refresh and
lost-event/overflow invalidations still perform full verification when needed.
No existing cache is deleted or automatically rebuilt for this change.

The added regression fails against the previous store: reopening its cached
fixture performs 50 file metadata checks. With the fix, successive parent/child
visits perform zero file checks and zero directory listings. Replaying one
persisted file-growth hint performs one file check and zero directory listings,
and the next visit reuses the updated total. These fixture results are not a
measurement of idle CPU in the user's restarted application.

## Follow-up: first-scan throughput

Initial enumeration now inserts new nondirectory records in groups of at most
64, within the existing cancellable transaction. The batch has at most 832 SQL
parameters. Prepared statements for child lookup and directory totals are reused;
fresh directories skip stale-record deletion because they had no prior children.
File records, hard-link accounting, mount boundaries and cached incremental
updates keep their existing semantics. Worker count and scan throttling rules
are unchanged. In-flight metadata is bounded to one batch, rather than an entire
tree in memory.

An alternating three-run comparison used identical release-optimized helpers,
100,000 distinct sparse regular files in 5,000 directories, and a new SQLite
database on each run. Each directory contained 20 files of 17–36 logical bytes;
all scans returned 2,650,000 bytes, 100,000 files and 5,000 folders. Filesystem
metadata was warm, and the desktop was not otherwise isolated. These figures
compare the store with the preceding navigation fix against the batched store;
they do not compare Lurviko against Filelight.

| Measurement | Before | After |
| --- | --- | --- |
| Wall time, runs 1/2/3 | 3,095 / 2,869 / 2,838 ms | 1,451 / 1,481 / 1,745 ms |
| Median wall time | 2,869 ms | 1,481 ms |
| Median process CPU time | 2.826 s | 1.462 s |
| Peak RSS range | 30,180–30,340 KiB | 30,216–30,328 KiB |

Median time fell by about 48%. This does not establish a speedup for cold HDDs,
network storage or the user's entire home directory. The 31-check size suite
passed after the optimization. An additional regression checks totals and
restart reuse across different batch boundaries, symbolic links, FIFOs, hard-link
growth and deletion. The application also builds successfully.

## Follow-up: startup root fill

The application now requests one initial `/` warmup 1.2 seconds after its UI is
created. It uses the existing serial size writer and its existing mount and
virtual-filesystem exclusions. No visible directory, retained UI consumer or
recursive watch is needed to start this work. An existing root total is reused;
already cached child trees with matching identities/timestamps are also reused
while an incomplete parent is filled. This is a cache warmup, not validation of
all offline changes; overflow invalidations remain available to visible readers.

A foreground size/selection request can cancel the startup batch. Before yielding,
the worker commits completed subtrees and marks open, incompletely enumerated
directories unknown. The pending initial fill resumes after foreground work;
ordinary foreground cancellation continues to roll back its transaction. Errors
do not cause an automatic retry loop. Finishing startup work releases its demand
and leaves no periodic root scan behind.

The 35-check size suite passed with startup coverage. The dedicated cases cover
startup with no visible-directory request, reuse across restart, mounted and
virtual exclusions, preserving partial results while yielding to navigation,
and retaining forced invalidations. The navigation case published its foreground
directory in 303 ms during the background scan. This fixture timing is not a
benchmark of startup on the user's full root filesystem.


## Follow-up: installed binary mismatch

After the user restarted Lurviko and still observed high CPU, the actual process
was inspected. It was running `/home/gkhng/.local/bin/lurviko` with SHA-256
`f0d53ae26f267f2451136bc65bdc30d0e96d81795ad4dd7c5b2db47f92cc0677`,
while the tested workspace build was
`cf788c37045e58374f3c934030be557245cc69c315e47c4681270b8278161c10`.
The old process retained separate inotify sets of 8,192 size-tree watches and
4,096 category watches. One pooled worker consumed about 95% of one CPU core
in the first sample; the GUI thread itself was idle. This is consistent with
about 12% total CPU on the eight-CPU machine, but does not identify an exact
function-level hot spot. Kernel perf permissions prevented sampling.

The tested executable was installed atomically at the existing user-local path
with a previous-binary backup in `/tmp/lurviko-before-demand-driven-install`.
The installed and built files now have identical SHA-256 hashes. The existing
window was not forcibly closed. The user restarted normally, and PID 488535
was verified to run the matching new hash. The former 8,192/4,096 watch sets
were absent; the remaining five active watches belonged to another existing
watcher, with zero watches in the new central service while Explore was open.

After startup settled, a ten-second `pidstat -u -d` observation reported 0.10%
CPU averaged on the one-core process scale (100% means one CPU), and 0 physical
read/write throughput. An independent six-second `/proc` delta reported zero
CPU ticks and zero physical read/write bytes. This is an observation of the
actual new application, not a universal idle guarantee or a controlled hardware
benchmark. Startup work initially consumed more CPU before it completed.
Earlier isolated measurements must not be treated as measurements of the old
installed process.

## Follow-up: external changes below the visible directory

Reported on 24 December 2026: the footer showed 27.44 GB for a folder that
`du` measured at 6.1 GB, and 254.19 GB for one of 37.9 GB. A read-only
comparison of the live cache with the disk found three independent causes.

1. **Deep external changes were never looked at.** Only the visible directory
   is watched. A cached, "known" root was answered from the database, and a
   subtree was reused whenever the timestamps of its top directory matched.
   Files deleted or created several levels down by another program (a shell,
   another file manager, a build) change only their own directory, so they
   stayed in the totals indefinitely. The larger folder still counted dozens of
   deleted 2.5 GiB disk images.
2. **Refresh skipped trees it had verified before.** `verifyTree()` skips a
   directory whose timestamps are unchanged and which was verified in the
   current verification epoch. The epoch only changes on a global invalidation
   and survives restarts, so in practice every tree verified once was skipped
   by every later explicit Refresh.
3. **Reused inode numbers were treated as hard links.** After updating a file,
   the store copied its size to every record with the same device and inode.
   ext4 reuses the inode number of a deleted file at once, so the stale record
   of a deleted file inherited the size of an unrelated new one: a deleted
   shell script was listed with the 17.9 GiB of a disk image.

Changes:

- A visible reader opening or returning to a directory (`request()`, a new
  `retain()`), and the window regaining focus (`revalidateVisible()`), ask for
  the cached tree to be compared with the disk. Trees of up to 50,000 cached
  files are verified file by file. Larger trees are compared by their
  directories only (`compareDirectories()`): one `statx` per cached directory,
  read 64 parent directories per SQL statement through the existing partial
  index, and a non-recursive listing of each directory whose timestamps moved.
  Creating, deleting or renaming an entry always changes its directory's
  timestamps, so this finds every such change at any depth without touching a
  file. Nothing is written for unchanged directories.
- The interval between two comparisons of one root is at least 5 seconds and
  at least 30 times the measured duration of the last one, so the work is
  bounded to a few percent of one core however often a folder is revisited.
  The work is cancellable and throttled like any other visible request, and a
  cancelled comparison keeps the listings it already applied.
- Explicit Refresh verifies every file and skips nothing. Resuming an
  interrupted verification by epoch remains for lost-event recovery only.
- A size is copied to other records of the same inode only if the file has
  more than one link and the recorded name still leads to that very inode.
- Prepared statements are forward-only. Qt otherwise caches every fetched row,
  which cost more than the queries themselves.

Measurements on the reporting machine, against a copy of its 1.6 GB cache
(6.4 million entries), NVMe/ext4, warm metadata, otherwise idle. Single runs.

| Tree | Before | After | `du` |
| --- | --- | --- | --- |
| 20,204 directories, 273,046 files | 27.30 GiB | 5.45 GiB | 5.45 GiB apparent, 6.16 GiB on disk |
| 11,977 directories, 77,381 files | 254.19 GiB | 37.81 GiB | 38.05 GiB on disk (sparse images) |
| Home, 455,524 directories, 4.9 million files | 773.5 GiB | 461.7 GiB | not measured |

| Comparison of an unchanged tree | Unthrottled wall time |
| --- | --- |
| 20,204 directories (directories only) | about 0.15 s |
| 77,381 files in 11,977 directories (file by file) | about 0.73 s |
| 455,524 directories (directories only) | 3.75 s, 3.6 CPU seconds |

The first comparison of the home directory after the fix listed 49,083 changed
directories and took 70 s unthrottled while a build was running; that is a
one-time catch-up. A visible, non-foreground request runs at about half speed
(11.5 s for the home directory, including the listing of one changed directory
holding 60,000 files). These figures are not a benchmark of cold metadata,
hard disks or network filesystems, where one `stat` per directory can be far
slower; the cost-proportional interval is what bounds the work there.

At this point totals were still logical sizes (allocated size for sparse
files), not allocated blocks, so a tree of many small files read lower than
`du` without `--apparent-size`. The last section replaces that accounting.

The size suite has 49 checks. New ones cover deep external deletion, creation
and replacement found by both comparisons with their listing and stat counts,
Refresh on an already verified tree, stale records with a reused inode number,
and the rate-limited comparison on focus return and on a new reader. The
Refresh and inode cases fail against the previous store.

## Follow-up: sizes are bytes on disk

Requested on 24 December 2026: the footer must show what a folder really
occupies on disk, without spending noticeably more CPU or memory. The earlier
accounting could not be corrected in place: it summed `min(allocated, length)`
per file, ignored the blocks of directories and counted a file once per name.

The total of a folder is now what `du -s` reports for it:

- every entry that is not a directory counts its allocated blocks
  (`st_blocks × 512`), so a small file counts its whole block and a sparse or
  never-written file only what was written;
- a directory counts its own blocks on top of its contents (`entries.own`,
  with `bytes = own + sum of children`). A comparison of a cached tree treats a
  changed block count like a changed timestamp, and a single reported path also
  refreshes its parent's own blocks;
- a file with several names (hard links) counts once inside the tree that is
  asked about, and in full when its other names lie outside that tree;
- symbolic links count their own blocks (usually none), never their target;
- other filesystems below the folder stay separate, as before.

"0 blocks" is believed on local filesystems. On FUSE, NFS, SMB, 9p, Ceph, AFS
and Coda, where it often only means "not reported", a regular file falls back
to its length; the filesystem type is asked once per device.

### Files with several names

What a tree holds twice depends on where one looks from, so it cannot be a
stored per-directory sum. Stored totals keep adding every name, which leaves
every update a plain difference along the ancestor chain. Names of files with
more than one link are marked (`entries.links`; a directory holds the number
of such names below it), and the answer for a requested tree subtracts, per
file with more than one marked name in that tree, all but one of them:

- trees without such names (nearly all) cost nothing: the count on the root
  record is below two and no query runs;
- the query enters only directories that hold such names and reads only those
  names from a covering partial index; its join order and index are stated,
  because left to itself SQLite walked every file record of the database
  (0.84 s for any tree in a 6.1 million entry database; with the stated plan a
  subtree with a few hundred such names takes 0.4 ms);
- the answer is kept per requested root until a marked name is added, removed
  or changed anywhere (counter `linked-names` in `cache_info`). Removals and
  changes are counted by triggers, so no write path can leave a kept answer
  stale; insertions are counted in code, because an insert trigger would run
  for every one of millions of ordinary files. Ordinary files do not touch
  the counter. An explicit Refresh always recomputes;
- a name recorded while its file had one name is marked when another name of
  that file turns up (one indexed lookup per file per work, not per name).

Selections count each selected folder this way, and selected plain files once
per file. Two selected folders that share a file still count it in both; the
per-child subtotals used for partial selections are not reused for a child
that holds such names, which gets its own request instead.

### Cache format

The cache moved to `directory-size-index/v2.sqlite`. Converting v1 would need
a fresh `stat` of every file, which is the whole cost of a scan, so v2 is
built anew: each tree is scanned once when it is first needed, and the startup
warmup of `/` does the rest in the background. The first worker removes the
v1 files (1.6 GB on the reporting machine).

### Measurements

Reporting machine, NVMe/ext4, warm metadata, other work running (load average
3 to 5), single runs unless stated. `du -sB1` was run directly after each scan.

| Tree | Index | `du -sB1` |
| --- | --- | --- |
| 20,203 directories, 273,046 files | 6,609,117,184 | 6,609,117,184 |
| 11,982 directories, 77,443 files, 4 names of shared files | 41,046,544,384 | 41,046,544,384 |

Six further subtrees of the home directory, chosen for their hard links and
answered from one scan of the whole home directory, were also identical to
`du -sB1` to the byte. The amount taken off for names of the same file was
5.13 GB of 18.4 GB recorded (a media folder kept by a sync tool), 1.51 GB
(a game library), 1.12 GB and 0.76 GB (two Rust `target` directories),
0.17 GB (a package store) and 0.05 GB (a `node_modules` tree; most of its
files have their other name in the package store outside it and count in
full).

Home directory, 456,099 directories and 4,895,233 files, of which 219,953 are
names of files with several names:

| Step | Result |
| --- | --- |
| First scan, unthrottled, on the loaded machine | 3 min 55 s, 198 CPU seconds, 68 MB peak memory, 1.20 GB database |
| Total after a comparison, against `du -sx` run right after it | 497,777,205,248 against 497,778,364,416: 1.1 MiB apart on a tree in use |
| Taken off for names of the same file | 14,436,581,376 bytes, worked out in 0.34 s, then kept |
| Cached total read by the reader | 4 to 5 ms |
| Comparison of the unchanged tree by directories | 12.8 s, 8.0 CPU seconds, 35 MB, including one changed directory of 60,000 files listed again |

`du` needed 67 s and 41 CPU seconds for the same tree.

Cost of a first scan compared with the previous store, counted in user-space
instructions (`perf stat`; repeated runs agree to three digits), because wall
and CPU time varied by more than the difference on the loaded machine:

| Tree | Before | After |
| --- | --- | --- |
| 20,203 directories, 273,046 files, no shared files | 19.57 billion | 20.14 billion (+3%) |
| One directory holding 80,000 names of four files | 4.98 billion, reporting 400,000,000 bytes | 6.10 billion (+23%), reporting 2,281,472 bytes as `du` does |

Peak memory of the scanning process was 43 MB before and after for the first
tree. An ordinary file record binds the same thirteen values as before; marked
names go through a statement of their own and pay for one more index entry,
which is what the second, artificial tree measures.

### Tests

The size suite has 53 checks and no longer compares with literal byte counts:
fixtures write real data, and every expectation comes from an independent
walk in the test that adds up blocks the way `du` does. One check also runs
`du` itself. New checks cover hard links inside and outside a tree, a name
marked later, the kept answer after a swap that leaves both the total and the
number of marked names unchanged (fails with a key made of those two), the
blocks of directories, and never-written files. The suite passes with its
fixtures on ext4 and on tmpfs, where directories occupy no blocks. The
Properties, content-index and file-operation suites were converted the same
way.

### Limits

- Totals follow `du`, so they share its view of copy-on-write filesystems:
  blocks shared between reflinked files or snapshots are counted per file.
- A selection of several folders that share hard-linked files counts those
  files once per folder (`du a b` in one run would count them once).
- The running figure shown during a first scan is a lower bound; a file with
  several names adds an equal share per name until the scan completes.
- Sizes of single files in lists and in Properties remain their length.
