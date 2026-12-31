#!/usr/bin/env python3
"""Exercise default applications, the Open With chooser and administrator link targets.

kio-admin is never reached: an empty admin: plugin that KIO refuses to load
shadows it, so no password is asked. The test supplies the rows itself.
"""
import json
import os
from pathlib import Path
import pwd
import shlex
import shutil
import socket
import subprocess
import tempfile
import time
import session_cleanup  # stops services the private D-Bus session activated

repo = Path(__file__).resolve().parents[1]
build = Path(os.environ.get("LURVIKO_TEST_BUILD_DIR", repo / "build")).resolve()


def application(folder, name, title, mime="", extra="", command="/usr/bin/true %U"):
    (folder / f"{name}.desktop").write_text(
        f"[Desktop Entry]\nType=Application\nName={title}\nIcon=accessories-text-editor\n"
        f"Exec={command}\n" + (f"MimeType={mime}\n" if mime else "") + extra)


with tempfile.TemporaryDirectory(prefix="lurviko-target-tests-") as temporary:
    root = Path(temporary).resolve()
    main = (repo / "src/main.cpp").read_text()
    includes = "\n".join(line for line in main.splitlines() if line.startswith('#include "'))
    registration = main[main.index('    qmlRegisterType<StorageModel>'):
                        main.index('    const QStringList launchLocations')]
    (root / "backend_test_types.h").write_text(includes)
    source = (repo / "tests/targets/target_integration.cpp").read_text()
    (root / "main.cpp").write_text(source.replace("// REGISTER_BACKEND_TYPES", registration))
    commands = subprocess.check_output(
        ["ninja", "-C", str(build), "-t", "commands", "lurviko"], text=True).splitlines()
    args = next(shlex.split(line) for line in commands
                if " -c " in line and line.endswith("/src/main.cpp"))
    args = args[:args.index("-MD")] + ["-I" + str(repo / "src"), "-I" + str(root)]
    subprocess.run([*args, "-o", str(root / "main.o"), "-c", str(root / "main.cpp")], cwd=build, check=True)
    link = shlex.split(next(line for line in commands if " -o lurviko " in line))
    link = [arg for arg in link if arg not in (":", "&&")
            and not arg.startswith("-Wl,--dependency-file=")]
    link = [str(root / "main.o") if arg == "CMakeFiles/lurviko.dir/src/main.cpp.o" else arg
            for arg in link]
    link[link.index("-o") + 1] = str(root / "target-tests")
    subprocess.run(link, cwd=build, check=True)

    # Found before the installed kio-admin, and refused by KIO.
    plugins = root / "plugins/kf6/kio"
    plugins.mkdir(parents=True)
    moc = json.loads((build / "CMakeFiles/lurviko_autogen.dir/AutogenInfo.json").read_text())["QT_MOC_EXECUTABLE"]
    worker = repo / "tests/targets/admin_worker.cpp"
    subprocess.run([moc, "-I" + str(worker.parent), str(worker), "-o", str(root / "admin_worker.moc")], check=True)
    subprocess.run([*args, "-fPIC", "-o", str(root / "admin.o"), "-c", str(worker)], cwd=build, check=True)
    libraries = [arg for arg in link if any(name in arg for name in ("KF6KIOCore", "KF6CoreAddons", "Qt6Core"))]
    subprocess.run([link[0], "-shared", "-o", str(plugins / "admin.so"), str(root / "admin.o"), *libraries],
                   cwd=build, check=True)

    applications = root / "data/applications"
    applications.mkdir(parents=True)
    application(applications, "lurviko-a-player", "Lurviko A Player", "video/mp4;text/plain;")
    application(applications, "lurviko-z-player", "Lurviko Z Player", "video/mp4;text/plain;")
    application(applications, "lurviko-hidden", "Lurviko Hidden Tool", extra="NoDisplay=true\n")
    launcher = root / "record"
    launcher.write_text(f'#!/bin/sh\nprintf "%s\\n" "$1" > "{root}/opened"\n')
    launcher.chmod(0o755)
    application(applications, "lurviko-unrelated", "Lurviko Ünrelated Tool", command=f"{launcher} %f")
    # Stand-ins, so nothing is sent to real devices or mail programs.
    tools = root / "bin"
    tools.mkdir()
    for name in ("kdeconnect-cli", "bluedevil-sendfile", "xdg-email"):
        tool = tools / name
        tool.write_text(f'#!/bin/sh\ncase "$1" in --list-available) echo "device1 Test Phone"; exit;; esac\n'
                        f'printf "%s\\n" "$@" > "{root}/{name}.tmp" && mv "{root}/{name}.tmp" "{root}/{name}.sent"\n')
        tool.chmod(0o755)
    # A bus that offers the OBEX service or not, whatever this machine has.
    services = root / "services"
    services.mkdir()
    for service in Path("/usr/share/dbus-1/services").glob("*.service"):
        if "obex" not in service.name:
            (services / service.name).symlink_to(service)
    obex = services / "org.bluez.obex.service"
    bus = root / "session.conf"
    standard = Path("/usr/share/dbus-1/session.conf").read_text()
    assert "<standard_session_servicedirs />" in standard
    bus.write_text(standard.replace("<standard_session_servicedirs />", f"<servicedir>{services}</servicedir>"))
    configuration = root / "config"
    configuration.mkdir()
    (configuration / "mimeapps.list").write_text(
        "[Default Applications]\nvideo/mp4=lurviko-a-player.desktop;\nvideo/x-m4v=lurviko-a-player.desktop;\n"
        "text/plain=lurviko-a-player.desktop;\n"
        "[Removed Associations]\nvideo/mp4=lurviko-z-player.desktop;\n")
    environment = dict(os.environ, QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software",
        XDG_CONFIG_HOME=str(configuration), XDG_DATA_HOME=str(root / "data"), XDG_CACHE_HOME=str(root / "cache"),
        QT_PLUGIN_PATH=os.pathsep.join(filter(None, (str(root / "plugins"), os.environ.get("QT_PLUGIN_PATH")))),
        LURVIKO_TARGET_TEST_ROOT=str(root), PATH=f"{tools}{os.pathsep}{os.environ['PATH']}")
    subprocess.run(["kbuildsycoca6", "--noincremental"], env=environment, check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
    command = ["dbus-run-session", "--config-file", str(bus), "--", str(root / "target-tests")]
    # kio-admin versions differ in what they report; both variants must work.
    # The first run also has the OBEX service, the second one lacks it.
    for variant in ({"LURVIKO_TARGET_TEST_OBEX": "1"}, {"LURVIKO_TARGET_TEST_LOCAL_PATHS": "1"}):
        obex.unlink(missing_ok=True)
        if "LURVIKO_TARGET_TEST_OBEX" in variant:
            obex.write_text("[D-BUS Service]\nName=org.bluez.obex\nExec=/usr/bin/false\n")
        session_cleanup.run(command, env=environment | variant, check=True, timeout=180)

    # The same through a real SSH server on this computer. The SFTP worker reads
    # ~/.ssh of the account, so a private folder is mounted over it, visible to
    # the test process only.
    ssh_home = Path(pwd.getpwuid(os.getuid()).pw_dir) / ".ssh"
    namespace = ["unshare", "--user", "--mount", "--map-current-user", "--keep-caps", "sh", "-c",
                 'mount --bind "$0" "$1" && shift && exec "$@"']
    sshd = shutil.which("sshd") or shutil.which("sshd", path="/usr/sbin:/usr/bin")
    keys = root / "ssh"
    keys.mkdir(mode=0o700)
    if not sshd or not shutil.which("ssh-keygen") or not shutil.which("unshare") or not ssh_home.is_dir() \
            or subprocess.run([*namespace, str(keys), str(ssh_home), "true"], stderr=subprocess.DEVNULL).returncode:
        print("SKIP: SFTP targets need sshd, ~/.ssh and user namespaces", flush=True)
    else:
        for key in (root / "host_key", keys / "id_ed25519"):
            subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(key)], check=True)
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
        host_key = " ".join((root / "host_key.pub").read_text().split()[:2])
        (keys / "known_hosts").write_text(f"[127.0.0.1]:{port} {host_key}\n")
        (root / "sshd_config").write_text(
            f"Port {port}\nListenAddress 127.0.0.1\nHostKey {root}/host_key\nPidFile none\nStrictModes no\nUsePAM no\n"
            f"AuthorizedKeysFile {keys}/id_ed25519.pub\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n"
            f"Subsystem sftp internal-sftp -d {root}/fixture/links\n")
        sftp = environment | {"LURVIKO_TARGET_TEST_SFTP": f"sftp://{pwd.getpwuid(os.getuid()).pw_name}@127.0.0.1:{port}"}
        sftp.pop("SSH_AUTH_SOCK", None)
        with open(root / "sshd.log", "w") as log:
            server = subprocess.Popen([sshd, "-D", "-e", "-f", str(root / "sshd_config")], stdin=subprocess.DEVNULL,
                                      stdout=log, stderr=log)
        try:
            for _ in range(100):
                with socket.socket() as probe:
                    if probe.connect_ex(("127.0.0.1", port)) == 0:
                        break
                time.sleep(0.05)
            session_cleanup.run([*namespace, str(keys), str(ssh_home), *command], env=sftp, check=True, timeout=180)
        except subprocess.SubprocessError:
            print((root / "sshd.log").read_text()[-2000:], flush=True)
            raise
        finally:
            server.terminate()
            server.wait(timeout=10)
