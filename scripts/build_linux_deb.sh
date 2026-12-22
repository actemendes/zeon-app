#!/usr/bin/env bash
# Builds the ZEON .deb for Ubuntu. Run inside Linux, on the oldest supported
# release: the interface binary requires at least the glibc it was built with.
#
#   scripts/build_linux_deb.sh [--revision <git sha>] [--skip-core] [--skip-generate]
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
core_dir="$repo_root/hiddify-core"
core_out="$core_dir/bin/linux"
revision=""
skip_core=0
skip_generate=0
while [ $# -gt 0 ]; do
  case "$1" in
    --revision) revision="$2"; shift 2 ;;
    --skip-core) skip_core=1; shift ;;
    --skip-generate) skip_generate=1; shift ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

fail() { echo "error: $*" >&2; exit 1; }
for tool in go flutter clang cmake ninja pkg-config dpkg-deb dpkg-shlibdeps convert patchelf; do
  command -v "$tool" >/dev/null || fail "$tool is not installed"
done

case "$(dpkg --print-architecture)" in
  amd64) deb_arch=amd64; flutter_arch=x64 ;;
  arm64) deb_arch=arm64; flutter_arch=arm64 ;;
  *) fail "unsupported architecture" ;;
esac

read -r full_version < <(sed -n 's/^version:[[:space:]]*//p' "$repo_root/pubspec.yaml")
version="${full_version%%+*}"
build_number="${full_version##*+}"
required_flutter="$(sed -n 's/^[[:space:]]*flutter:[[:space:]]*^\([0-9.]*\)[[:space:]]*$/\1/p' "$repo_root/pubspec.yaml" | head -n 1)"
actual_flutter="$(flutter --version --machine | sed -n 's/.*"frameworkVersion": "\([^"]*\)".*/\1/p')"
[ "$actual_flutter" = "$required_flutter" ] || fail "Flutter $required_flutter is required, found $actual_flutter"
if [ -z "$revision" ]; then
  revision="$(git -C "$repo_root" rev-parse HEAD 2>/dev/null || echo unknown)"
fi

if [ "$skip_core" = 0 ]; then
  echo "== Core"
  # Same tags as the Windows core. purego loads Cronet at run time, so the
  # core needs no C toolchain and does not depend on the build host's glibc.
  tags="with_gvisor,with_quic,with_wireguard,with_utls,with_clash_api,with_grpc,with_awg,tfogo_checklinkname0,with_naive_outbound,with_conntrack,zeon_ru_direct_dns,with_purego"
  required_go="$(awk '$1 == "go" { print $2; exit }' "$core_dir/go.mod")"
  export GOTOOLCHAIN="go$required_go" GOFLAGS="-buildvcs=false -mod=readonly"
  mkdir -p "$core_out"
  (
    cd "$core_dir"
    CGO_ENABLED=0 go build -trimpath -tags "$tags" -o "$core_out/zeon-core" -ldflags "-s -w -checklinkname=0 -buildid= \
      -X main.buildRevision=$revision -X main.coreBuildTags=$tags -X main.upstreamVersion=v1.13.21 \
      -X github.com/hiddify/hiddify-core/v2/hcommon/constants.Version=zeon-$revision \
      -X github.com/sagernet/sing-box/constant.Version=1.13.21-zeon.1-$revision" ./platform/linux
    cronet_dir="$(go list -m -f '{{.Dir}}' "github.com/sagernet/cronet-go/lib/linux_$deb_arch")"
    install -m 0644 "$cronet_dir/libcronet.so" "$core_out/libcronet.so"
  )
fi
[ -x "$core_out/zeon-core" ] && [ -f "$core_out/libcronet.so" ] || fail "the core is not built"

echo "== Interface"
cd "$repo_root"
if [ "$skip_generate" = 0 ]; then
  flutter pub get --enforce-lockfile
  dart run build_runner build --delete-conflicting-outputs
fi
flutter build linux --release --target lib/main_prod.dart \
  --dart-define "app_version=$version" --dart-define "app_build_number=$build_number"
bundle="$repo_root/build/linux/$flutter_arch/release/bundle"

echo "== Package"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
root="$stage/zeon"
files="$repo_root/linux/packaging/deb/files"
install -d "$root/DEBIAN" "$root/opt" "$root/usr/bin"
cp -a "$bundle" "$root/opt/zeon"
find "$root/opt/zeon" -type d -exec chmod 0755 {} + -o -type f -exec chmod 0644 {} +
chmod 0755 "$root/opt/zeon/zeon" "$root/opt/zeon/lib/zeon-core"
[ ! -f "$root/opt/zeon/bin/crashpad_handler" ] || chmod 0755 "$root/opt/zeon/bin/crashpad_handler"
# CMake leaves the build directory in the plugins' library search path.
find "$root/opt/zeon/lib" -name 'lib*_plugin.so' -exec patchelf --set-rpath '$ORIGIN' {} +
ln -s /opt/zeon/zeon "$root/usr/bin/zeon"
install -Dm 0644 "$files/zeon.desktop" "$root/usr/share/applications/zeon.desktop"
install -Dm 0644 "$files/50-zeon-resolved.rules" "$root/usr/share/polkit-1/rules.d/50-zeon-resolved.rules"
# Ubuntu 22.04 ships polkit 0.105, which reads only the older format.
install -Dm 0644 "$files/50-zeon-resolved.pkla" "$root/var/lib/polkit-1/localauthority/10-vendor.d/50-zeon-resolved.pkla"
install -Dm 0644 "$repo_root/linux/packaging/app.zeonvpn.com.appdata.xml" "$root/usr/share/metainfo/app.zeonvpn.com.metainfo.xml"
install -Dm 0644 "$repo_root/LICENSE.md" "$root/usr/share/doc/zeon/copyright"
for size in 16 24 32 48 64 128 256 512; do
  icon="$root/usr/share/icons/hicolor/${size}x${size}/apps/zeon.png"
  install -d "$(dirname "$icon")"
  # The source keeps a wide transparent margin for Android masks.
  convert "$repo_root/assets/images/source/ic_launcher_border.png" -trim +repage \
    -resize "$((size * 15 / 16))x$((size * 15 / 16))" -gravity center -background none -extent "${size}x${size}" \
    -strip "$icon"
done
find "$root/usr" "$root/var" -type d -exec chmod 0755 {} +
install -m 0755 "$files/postinst" "$root/DEBIAN/postinst"

mkdir -p "$stage/debian"
printf 'Source: zeon\n\nPackage: zeon\nArchitecture: any\n' > "$stage/debian/control"
mapfile -t binaries < <(find "$root/opt/zeon" -type f \( -name '*.so' -o -name zeon -o -name zeon-core -o -name crashpad_handler \) ! -name libapp.so)
depends="$(cd "$stage" && dpkg-shlibdeps -O --ignore-missing-info -l"$root/opt/zeon/lib" "${binaries[@]}" 2>"$stage/shlibdeps.log" | sed -n 's/^shlibs:Depends=//p')" \
  || { cat "$stage/shlibdeps.log" >&2; fail "could not compute dependencies"; }

cat > "$root/DEBIAN/control" <<CONTROL
Package: zeon
Version: $version+$build_number
Architecture: $deb_arch
Maintainer: ZEON <linux@zeonvpn.com>
Section: net
Priority: optional
Installed-Size: $(du -sk --exclude=DEBIAN "$root" | cut -f1)
Depends: $depends, libcap2-bin, libglib2.0-bin, gsettings-desktop-schemas, zenity
Recommends: fonts-noto-color-emoji, systemd-resolved | systemd (<< 251)
Homepage: https://zeon-vps.net
Description: VPN client for ZEON servers
 Connects through a system proxy, a local proxy or a TUN
 interface that covers the whole system.
CONTROL

output_dir="$repo_root/out/installers/linux"
mkdir -p "$output_dir"
package="$output_dir/ZEON-$version+$build_number-Ubuntu-$deb_arch.deb"
dpkg-deb --root-owner-group -Zxz --build "$root" "$package" >/dev/null
echo "Published: $package"
echo "SHA-256:   $(sha256sum "$package" | cut -d' ' -f1)"
