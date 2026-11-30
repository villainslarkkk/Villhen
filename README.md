# DeadHEN

## DeadHEN build for PS4 14.02

Run `bash build.sh test` with LLVM and Python 3 installed. This produces
`build/deadhen.bin` and copies the same file to
`ps4-akatsuki-jailbreak-main/deadhen.bin`. Akatsuki's default launch loads that
file, recognizes its SHN1 header, applies the kernel patchset, and starts the
rebuilt entry without the old loader's fixed-offset code edits.

With Node.js available, `node tools/browser_tests.mjs` also checks the browser
launch, manual start and retry behavior using mocked native calls and the
actual rebuilt payload.

The active `afterglow-g.js` follows the supplied raw13 chain and automatically
loads `deadhen.bin`. It prefetches and validates the 14.02 image before the
kernel stage, confirms the embedded patchset completed, and starts the full
rebuilt entry without the legacy diagnostic NOPs. It holds payload startup
if descriptor cleanup fails, and retains profile options and startup logging.

Five startup features are included:

1. Default, minimal, and debug binaries in `build/`, plus an opt-in full profile.
2. Individual switches for FTP, kernel logging, the payload receiver, menu,
   shell patches, notifications, and module preload.
3. Configurable process wait attempts and delays, with bounded loader waits.
4. Readable startup stages and optional-service warnings in Akatsuki's log.
5. A Python tool to validate, configure, diagnose, and send the payload.

Examples:

```sh
python3 tools/payload.py inspect build/deadhen.bin
python3 tools/payload.py configure build/deadhen.bin --profile minimal -o build/custom.bin
python3 tools/payload.py configure build/deadhen.bin --disable ftp payloader --attempts 12 -o build/custom.bin
python3 tools/payload.py send build/deadhen.bin PS4_IP --port 9090
python3 tools/payload.py status --stage 0xe7 --value 3
```

The sender requires an existing TCP payload receiver on the console.
Akatsuki accepts `shnprofile=full|minimal|debug`, `shndisable=ftp,payloader`,
`shnattempts=12`, `shndelay=500`, and `shnstop=0` as launch-page query parameters.
Delay values use the kernel's pause ticks. A stop stage of 2–13 deliberately
ends startup at that loader stage; 0 disables this diagnostic mode.

This build integrates the supplied 14.02 kernel, ShellCore, ShellUI, debug
settings and Remote Play offsets. The `DEADC0DE` disc-check placeholder is
excluded from the patch writers. The supplied table still has no current-thread
or pthread offsets for the older optional service loaders. The native menu
resolves pthread functions from ShellUI's loaded libkernel and requires a
readable thread-local context before starting. It maps and zeroes the full
ELF, applies its relocations, and calls the entry through a pthread with a
valid stack and return address. The menu waits for the ShellUI Mono runtime
before initialization and verifies the SettingsRoot and XML resource hooks
before reporting success. A pending thread keeps its mappings alive.

On 14.02, the native hook writer copies and fills protected ShellUI code
through the current-process memory syscall. Its executable trampolines use
a bounded 4 MiB arena with 16 KiB page alignment. The native settings hook
constructors and handlers remain active, and initialization stages and code
write counts appear in Akatsuki's log. The bootstrap calls the ELF with a
normal return address and returns through pthread for thread cleanup.

After updating the payload, fully power off the PS4 and launch the default
`deadhen.bin` again. Open **Settings → DeadHEN** after startup. Successful
registration logs `[DeadHEN] menu settings hooks: installed`; a failed or pending
initialization logs its stage and write count.

The default binary enables the native menu, shell patches and the load
notification, with FTP enabled on a first boot. Saved server preferences in
the existing settings file take precedence. Dashboard contains FTP on port
2121, binloader on port 9021 and Package Installer. With the menu enabled,
both server modules stay resident in ShellUI on real pthreads, including
when their listeners are switched off. Their event flags therefore exist
before Settings reads or changes a checkbox. The controls check each module's
own bind/listen/close results, preserve the shared network runtime, and record
startup and toggle errors in `/user/data/DeadHEN/services.log`. Existing
event names and settings IDs retain their compatibility ABI.

The receiver's 14.02 ELF/BIN handoff also uses a proper pthread and TLS instead
of the old loader's missing offsets. That launch does not need Mono or a menu
arena. A timeout retains the code and stack of a thread that may still run.
Profiles without the menu retain standalone FTP; a standalone binloader
profile uses the ShellUI bootstrap.
The native settings menu keeps only the About tab. All vendor settings,
download and diagnostics pages are removed from the XML, and the custom
tool catalog is native-only: 32 actions in `src/menu_boot/features.c`
with IDs independent of the bundled settings handlers.
The 32 native actions (session, backups, network checks, history,
personalization, library, game info, packages, favorites, homebrew checks)
have no XML entries now; they stay available to the native registry and the
host tests. Task work runs on a real pthread with a 2 MiB stack, one active
task at a time; exported reports are written to `/user/data/DeadHEN/`.
Package header checks and SHA-256 fingerprints do not verify Sony signatures
or guarantee that an app will run.

The custom registry bridge calls the original native registry initializer
and preserves its return value. Each action receives its own checked
descriptor and callback. Bootstrap code and image data remain within the
loader's verified 1 MiB image limit; the native XML and compressed stream keep
their original fixed limits.

Host tests verify loading, packaging,
image decoding, partial writes, service transitions and payload handoff
failures. SceNet operations use fixtures with real pthreads and local
socketpairs; actual TCP listeners, console startup and menu behavior require
a PS4 14.02 hardware run. `bash build.sh test` checks the build before atomically
refreshing the hosted files. `DEADHEN_PUBLISH=0` keeps a validation build local.

Browser pages, splash artwork, native branding images, Settings rows, menu
pages and notifications use the supplied root
`deadhen.img`. It is a 192×192 WebP, converted losslessly to a PNG with alpha
for the PS4, and published as `/user/data/DeadHEN/deadhen.img`, with the
Settings row using the fresh `/user/data/deadhen.img` URI. The PS Plus-area
tile uses `/user/data/deadhen.dds`: a 256×256 DXT5 texture with all nine
mipmaps, derived from the same supplied image in the native texture format.
Fresh filenames replace the old cached texture URI. Native PNG length fields
match the actual replacement data, and the exporter completes partial writes
and truncates previous files. The checked-in PNG/DDS caches and
source hash allow normal builds without an image library; changing the source
image requires Pillow or libwebp to regenerate the cache. Native avatar,
overlay and splash thumbnails are derived from the same source to fit their
original image and payload slots. Every XML `icon` attribute is replaced with
the published DeadHEN image URI.

On the console, startup sends a PS4 notification reading
`DeadHEN V1.0.0 loaded, Coded by ItsSploited-IDntUseModz`.
The sender uses a valid icon URI, falls back to `/dev/notification0` with a
complete packet in user memory if the kernel notification call fails, and
records delivery errors in the startup log.

The post-notification freeze repairs restore the mailbox hooks' caller SELF
context and normal request forwarding, all eleven PFS mount arguments, the
current kernel thread for crypto calls, and the header decryption IV. RSA,
HMAC and PFS records now use contiguous ABI objects instead of overflowing
unrelated stack variables. Key failures release the PFS lock and clear the
actual installed indices. Module snapshots skip the list header and include
every real mapping; settings map requests report insufficient buffer capacity
without reallocating caller memory. Host regressions cover these paths. The
kernel ELF is linked as PIE so asset pointers relocate with its actual load
address, including the AES key used by the repaired header path. The
rebuilt binary still needs a cold-boot PS4 test to confirm the freeze is gone.

Delayed app crashes exposed additional runtime problems. The block-loading
hooks now take the SELF context from the 14.02 kernel's live R14/R15 registers.
Each crypto operation owns an aligned FPU context, so overlapping loads restore
their own saved state. Kernel command entries return command values through
`td_retval` and return zero through the syscall errno path. Startup callbacks
end before the payload enters its service loop; logging and shared buffers
check their owning thread or process before accessing browser resources.
Regression tests cover overlapping crypto, normal signed module forwarding,
fake header restoration, syscall return values and later process callbacks.

To host locally, run this from the project directory:

```sh
python3 ps4-akatsuki-jailbreak-main/server.py 8000
```

Keep the PC and PS4 on the same LAN. Open the printed **Console** URL
on the console. Akatsuki launches the included rebuilt `deadhen.bin`
automatically. Allow TCP port 8000
through the PC firewall if the page is unreachable. Use the PC's LAN IP on the
PS4; `localhost` points back to whichever device opens it.

For a free public URL, install
[cloudflared](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/)
and run this Python launcher from the project directory:

```sh
python3 forward.py
```

It prints `DeadHEN V1.0.0 loaded, Coded by ItsSploited-IDntUseModz`, starts Akatsuki and
a Cloudflare Quick Tunnel, and prints the **PS4 browser** URL once the tunnel
connects. The URL is saved in `public-url.txt` while the
launcher runs. Keep the terminal open; each launch gets a temporary URL.
Windows users can double-click `forward.bat`. This serves the same rebuilt
14.02 binary and needs no Cloudflare account or router port forwarding.

WebKit retries default to 15 attempts. The page shows each attempt and the
actual failure reason, then stops. Rejected safety checks stop immediately;
they never fall through to another retry. `attempts=1`–`attempts=15` can set a
different bounded limit. Recoverable Afterglow misses also use this limit.
The active chain is the supplied variant whose final call loaded `debug.bin`,
with that handoff now loading our rebuilt `deadhen.bin`. Restored pages wait
for a manual start. These UI and
retry changes do not establish the cause of a console crash during payload startup.

## Finally Open Source

After years, DeadHEN is finally open source.

This is not simply about making code public.

It means allowing ideas to keep living, evolving, and becoming something different from what they were at the beginning.

Code should not be a cage.

Knowledge should not depend on someone else's permission.

And above all, **a developer should be free**.

Free to study.

Free to modify.

Free to criticize.

Free to improve.

Free to take a completely different path.

---

## Developers Are Free

A developer should not need someone's approval to have an idea.

They should not be afraid to express a different technical opinion.

They should not feel forced to follow a specific vision simply because someone else got there first.

Technology has always grown through discussion and comparison.

Through people who questioned what already existed.

Through people who tried something new even when others thought there was no point in doing so.

Freedom of thought creates ideas.

Freedom of speech creates discussion.

Discussion creates progress.

And without freedom, a community slowly stops being a community.

---

## No One Owns Ideas

A project can have an author.

Code can have a history.

But once an idea is shared, it can become the starting point for hundreds of other ideas.

Someone can read a function and rewrite it better.

Someone can find a mistake that nobody noticed before.

Someone can use part of a project to build something we cannot even imagine today.

That is the value of open source.

Not controlling what others will do.

**Giving them the freedom to do it.**

---

## Creativity Always Wins

You can restrict a repository.

You can shut down a project.

You can tell someone that a certain idea should not be developed.

But you cannot stop people from thinking.

Creativity always finds a way.

Every important project exists because, at some point, someone decided to ignore conventional thinking and try something different.

Developers must have the freedom to experiment.

To fail.

To start again.

To create forks.

To rewrite parts of the code.

To build something completely new.

No community should ever be afraid of new ideas.

---

## Build. Break. Learn. Improve.

This repository exists so the code can be studied.

Read it.

Analyze it.

Modify it.

Rewrite it.

Find what does not work.

Improve what can be improved.

And if you think you can build something completely different, do it.

Do not wait for someone's permission to be creative.

Knowledge grows when it is shared.

It dies when it is kept only to be controlled.

---

## Freedom of Speech, Freedom to Develop

Being free also means being free to disagree.

A healthy community is not made of people who all think the same way.

It is made of people who can discuss, criticize, and propose alternatives while maintaining mutual respect.

No name should be more important than ideas.

No team should be more important than the community.

No opinion should be considered untouchable.

Code can be discussed.

Decisions can be criticized.

Ideas can be replaced by better ideas.

That is how progress happens.

---

## A New Chapter

Making DeadHEN open source does not mean ending a story.

It means stopping the attempt to decide where that story must end.

From this moment on, the code can be studied, modified, and reinterpreted by anyone who has something to create.

Maybe someone will make only a small change.

Maybe someone will create a fork.

Maybe someone will take a concept found here and build something completely different from it.

And that is exactly the point.

**Developers are free.**

Ideas must be able to move.

Knowledge must be able to be shared.

Creativity should never have to ask for permission.

---

> **Think freely.**
>
> **Speak freely.**
>
> **Code freely.**
>
> **Create without permission.**

---

## Credits

Original payload development: **SiSTRo**.

**Open source publication and repository: Zer0day & an unknown friend.**

---

**DeadHEN**

For research.  
For developers.  
For freedom.

**Creativity always wins.**
