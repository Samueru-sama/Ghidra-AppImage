#!/bin/sh

set -eu

ARCH=$(uname -m)

echo "Installing package dependencies..."
echo "---------------------------------------------------------------"
# ghidra depends on java-environment, but a JRE is enough to run it
case "$ARCH" in
	x86_64)
		JBR_ARCH=x64
		pacman -Syu --noconfirm --assume-installed java-environment=25 \
			ghidra wayland libxkbcommon
		;;
	aarch64)
		JBR_ARCH=aarch64
		pacman -Syu --noconfirm --assume-installed java-environment=25 \
			wayland libxkbcommon
		# Arch Linux ARM does not package Ghidra; reuse the platform-independent
		# files from Arch's x86_64 package and build the native binaries below.
		GHIDRA_PKG=$(curl -fsSL \
			https://archlinux.org/packages/extra/x86_64/ghidra/json/ |
			sed 's/[()",{} ]/\n/g' |
			grep -o -m 1 'ghidra-[^ ]*\.pkg\.tar\.zst')
		GHIDRA_VERSION=${GHIDRA_PKG#ghidra-}
		echo "${GHIDRA_VERSION%-x86_64.pkg.tar.zst}" > /opt/ghidra-version
		curl -fL -o /tmp/ghidra.pkg.tar.zst \
			"https://geo.mirror.pkgbuild.com/extra/os/x86_64/$GHIDRA_PKG"
		bsdtar -xf /tmp/ghidra.pkg.tar.zst -C /
		rm -f /tmp/ghidra.pkg.tar.zst
		;;
	*)
		echo "Unsupported architecture: $ARCH"
		exit 1
		;;
esac

echo "Installing debloated packages..."
echo "---------------------------------------------------------------"
get-debloated-pkgs --add-common --prefer-nano

rm -rf /opt/ghidra/Extensions/Ghidra/Skeleton/src /opt/ghidra/GPL/DMG/src /opt/ghidra/docs /opt/ghidra/licenses /opt/ghidra/GPL/licenses

# ghidra's launchers ask for a JDK, but a JRE can run it just fine
sed -i 's/JAVA_TYPE_ARG="-jdk_home"/JAVA_TYPE_ARG="-java_home"/' /opt/ghidra/support/launch.sh
grep -q 'JAVA_TYPE_ARG="-java_home"' /opt/ghidra/support/launch.sh

JBR_VERSION=25.0.5.1
JBR_BUILD=b635.117
JBR_TARBALL="jbrsdk-${JBR_VERSION}-linux-${JBR_ARCH}-${JBR_BUILD}.tar.gz"
mkdir -p /usr/lib/jvm
curl -fL -o "/usr/lib/jvm/$JBR_TARBALL" "https://cache-redirector.jetbrains.com/intellij-jbr/$JBR_TARBALL"
curl -fL -o "/usr/lib/jvm/$JBR_TARBALL.checksum" "https://cache-redirector.jetbrains.com/intellij-jbr/$JBR_TARBALL.checksum"
(cd /usr/lib/jvm && sha512sum -c "$JBR_TARBALL.checksum" && tar -xzf "$JBR_TARBALL" && rm -f "$JBR_TARBALL" "$JBR_TARBALL.checksum")

jbr_sdk="/usr/lib/jvm/jbrsdk-${JBR_VERSION}-linux-${JBR_ARCH}-${JBR_BUILD}"
if [ "$ARCH" = aarch64 ]; then
	echo "Building Ghidra native binaries..."
	(
		cd /opt/ghidra/support/gradle
		JAVA_HOME="$jbr_sdk" PATH="$jbr_sdk/bin:$PATH" \
			./gradlew --no-daemon buildNatives
	)
	for component in \
		Ghidra/Features/Decompiler \
		Ghidra/Features/FileFormats \
		GPL/DemanglerGnu; do
		mkdir -p "/opt/ghidra/$component/os/linux_arm_64"
		cp -a "/opt/ghidra/$component/build/os/linux_arm_64/." \
			"/opt/ghidra/$component/os/linux_arm_64/"
	done
	rm -rf /opt/ghidra/Ghidra/Features/Decompiler/build \
		/opt/ghidra/Ghidra/Features/FileFormats/build \
		/opt/ghidra/Ghidra/Features/PDB/build \
		/opt/ghidra/GPL/DemanglerGnu/build \
		/opt/ghidra/support/gradle/build \
		/opt/ghidra/support/gradle/.gradle \
		/opt/ghidra/Ghidra/Features/Decompiler/os/linux_x86_64 \
		/opt/ghidra/Ghidra/Features/FileFormats/os/linux_x86_64 \
		/opt/ghidra/GPL/DemanglerGnu/os/linux_x86_64 \
		/opt/ghidra/Extensions/Ghidra/Skeleton/os/linux_x86_64
fi
rm -rf /opt/ghidra/GPL/DemanglerGnu/src

# Build a minimal runtime with the modules Ghidra uses.
jbr_modules=java.base,java.desktop,java.instrument,java.net.http,java.rmi
jbr_modules=$jbr_modules,java.scripting,java.security.jgss,java.sql,jdk.charsets
jbr_modules=$jbr_modules,jdk.compiler,jdk.httpserver,jdk.jfr,jdk.jshell
jbr_modules=$jbr_modules,jdk.management,jdk.net,jdk.security.auth,jdk.unsupported
"$jbr_sdk/bin/jlink" \
	--add-modules "$jbr_modules" \
	--strip-debug --no-header-files --no-man-pages --compress=zip-6 \
	--output /usr/lib/jvm/jbr
rm -rf "$jbr_sdk"
find /usr/lib/jvm/jbr/lib -type f -name '*.so' -exec strip --strip-unneeded {} +

mkdir -p ./AppDir/bin
cp -rv /opt/ghidra/* ./AppDir/bin
