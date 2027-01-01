"""Comprueba el APK firmado desde el código de la versión correspondiente."""

import argparse
import hashlib
import os
import re
import subprocess
from pathlib import Path


PACKAGE = "com.ganaderov.mobile.estable"
CERTIFICATE = "893ace276220057ba147ffa3d936f5ac117e020317faf6d9b73453c51b1cee26"
ROOT = Path(__file__).resolve().parents[1]


def check(condition, message):
    if not condition:
        raise SystemExit(message)


def run(*args):
    result = subprocess.run(args, capture_output=True, encoding="utf-8", errors="replace")
    if result.returncode:
        raise SystemExit(result.stderr or result.stdout or f"Falló {args[0]}")
    return result.stdout


def verify(apk, tools):
    check(apk.is_file(), "No se encontró el APK.")
    check(tools.is_dir(), f"No se encontró Android Build Tools en {tools}")
    suffix = ".exe" if os.name == "nt" else ""
    aapt = tools / f"aapt{suffix}"
    java = Path(os.environ["JAVA_HOME"]) / "bin" / f"java{suffix}" if "JAVA_HOME" in os.environ else "java"
    proof = run(java, "-jar", tools / "lib/apksigner.jar", "verify", "--verbose", "--print-certs", apk)
    digests = re.findall(r"^Signer #\d+ certificate SHA-256 digest: (\w+)$", proof, re.M)
    check(digests == [CERTIFICATE], "El certificado no corresponde a Ganaderov Estable.")
    for scheme in ("v2", "v3"):
        check(re.search(rf"^Verified using {scheme} scheme .*: true$", proof, re.M), f"Falta firma {scheme}.")

    pubspec = (ROOT / "pubspec.yaml").read_text(encoding="utf-8")
    version = re.search(r"^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$", pubspec, re.M)
    check(version, "No se encontró la versión de producción en pubspec.yaml.")
    name, code = version.groups()
    info = run(aapt, "dump", "badging", apk)
    expected = f"package: name='{PACKAGE}' versionCode='{code}' versionName='{name}'"
    check(info.startswith(expected), "Paquete o versión inesperados.")
    check("application-label:'Ganaderov Estable'" in info, "Nombre de app inesperado.")
    check("application-debuggable" not in info, "El APK permite depuración.")
    check("uses-permission: name='android.permission.INTERNET'" in info, "Falta el permiso de Internet.")
    check("launchable-activity: name='com.ganaderov.mobile.MainActivity'" in info, "Actividad inesperada.")

    manifest = run(aapt, "dump", "xmltree", apk, "AndroidManifest.xml")
    for field, value in (("scheme", PACKAGE), ("host", "auth"), ("path", "/callback")):
        values = re.findall(rf'android:{field}\(0x\w+\)="([^"]+)"', manifest)
        check(values == [value], f"Retorno de autenticación inesperado en {field}.")
    check(f'"{PACKAGE}.photo_share"' in manifest, "Proveedor de fotos incorrecto.")
    run(tools / f"zipalign{suffix}", "-c", "-P", "16", "4", apk)

    with apk.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    sidecar = apk.with_name(apk.name + ".sha256")
    check(sidecar.is_file(), f"Falta {sidecar.name}.")
    check(sidecar.read_text(encoding="ascii").strip() == f"{digest}  {apk.name}", "SHA-256 incorrecto.")
    print(f"Ganaderov Estable {name}+{code}  {PACKAGE}")
    print(f"Certificado SHA-256  {CERTIFICATE}")
    print(f"{digest}  {apk.name}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path)
    args = parser.parse_args()
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    check(sdk, "Define ANDROID_HOME con la ruta del SDK de Android.")
    verify(args.apk.resolve(), Path(sdk) / "build-tools/36.0.0")
