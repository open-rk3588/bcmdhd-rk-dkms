#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
#
# Build bcmdhd_{pcie,sdio,usb}.ko and dhd_static_buf_{pcie,sdio,usb}.ko against
# a given kernel tree.  Also used by DKMS (see dkms.conf).
#
# Usage: scripts/build.sh [options] <kernel-source-dir>
#
# Options:
#   -b, --bus BUS       bus variant: pcie, sdio, usb or all (default: all)
#   -a ARCH             target arch (default: detected from kernel .config)
#   -c CROSS_COMPILE    toolchain prefix (default: auto-detected)
#   -o KBUILD_OUTPUT    kernel build output directory for O= builds
#   -j JOBS             parallel jobs (default: nproc)
#       --no-prepare    fail instead of building the kernel when Module.symvers
#                       is missing
#       --clean         only remove build products, then exit
#   -h, --help          show this help
#
# Environment: ARCH, CROSS_COMPILE, KBUILD_OUTPUT, JOBS, BCMDHD_MAKE_ARGS.
#
# The kernel must be configured (.config).  If it has not been built yet, the
# script builds its modules first so that Module.symvers exists; otherwise the
# resulting .ko cannot be resolved against the kernel's exported symbols.

set -u -o pipefail

die() {
	printf 'error: %s\n' "$*" >&2
	exit 1
}

note() {
	printf '==> %s\n' "$*"
}

usage() {
	sed -n '4,24p' "$0" | sed 's/^# \{0,1\}//'
}

KERNEL_DIR=
BUS_ARG=${BUS:-all}
ARCH_ARG=${ARCH:-}
CROSS_ARG=${CROSS_COMPILE:-}
OUT_DIR=${KBUILD_OUTPUT:-${O:-}}
JOBS=${JOBS:-$(nproc)}
AUTO_PREPARE=1
CLEAN_ONLY=0

while [ $# -gt 0 ]; do
	case "$1" in
	-b | --bus)
		[ $# -ge 2 ] || die "$1 needs an argument"
		BUS_ARG=$2
		shift 2
		;;
	--bus=*)
		BUS_ARG=${1#--bus=}
		shift
		;;
	-a)
		[ $# -ge 2 ] || die "-a needs an argument"
		ARCH_ARG=$2
		shift 2
		;;
	-a*)
		ARCH_ARG=${1#-a}
		shift
		;;
	-c)
		[ $# -ge 2 ] || die "-c needs an argument"
		CROSS_ARG=$2
		shift 2
		;;
	-c*)
		CROSS_ARG=${1#-c}
		shift
		;;
	-o)
		[ $# -ge 2 ] || die "-o needs an argument"
		OUT_DIR=$2
		shift 2
		;;
	-o*)
		OUT_DIR=${1#-o}
		shift
		;;
	-j)
		[ $# -ge 2 ] || die "-j needs an argument"
		JOBS=$2
		shift 2
		;;
	-j*)
		JOBS=${1#-j}
		shift
		;;
	--no-prepare)
		AUTO_PREPARE=0
		shift
		;;
	--clean)
		CLEAN_ONLY=1
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	-*)
		die "unknown option: $1"
		;;
	*)
		[ -z "$KERNEL_DIR" ] || die "only one kernel build directory is accepted"
		KERNEL_DIR=$1
		shift
		;;
	esac
done

[ -n "$KERNEL_DIR" ] || {
	usage >&2
	exit 2
}

case "$BUS_ARG" in
pcie | sdio | usb | all) ;;
*) die "invalid bus '$BUS_ARG' (pcie, sdio, usb or all)" ;;
esac

case "$JOBS" in
'' | *[!0-9]*) die "invalid job count: $JOBS" ;;
esac

DRIVER_DIR=$(cd "$(dirname "$0")/.." && pwd)
SRC_DIR=$DRIVER_DIR/src
[ -f "$SRC_DIR/Makefile" ] || die "driver sources not found in $SRC_DIR"

if [ "$CLEAN_ONLY" -eq 1 ]; then
	if [ -d "$KERNEL_DIR" ]; then
		clean_args=(-C "$(realpath "$KERNEL_DIR")")
		[ -n "$OUT_DIR" ] && clean_args+=(O="$OUT_DIR")
		make "${clean_args[@]}" M="$SRC_DIR" clean >/dev/null 2>&1 || true
	fi
	rm -f "$SRC_DIR"/bcmdhd_*.ko "$SRC_DIR"/dhd_static_buf_*.ko
	exit 0
fi

KERNEL_DIR=$(realpath "$KERNEL_DIR" 2>/dev/null) || die "cannot resolve $KERNEL_DIR"
[ -f "$KERNEL_DIR/Makefile" ] || die "not a kernel tree: $KERNEL_DIR"

if [ -n "$OUT_DIR" ]; then
	OUT_DIR=$(realpath "$OUT_DIR") || die "cannot resolve $OUT_DIR"
fi
OBJ_DIR=${OUT_DIR:-$KERNEL_DIR}

[ -f "$OBJ_DIR/.config" ] ||
	die "kernel is not configured: $OBJ_DIR/.config not found (run 'make defconfig' first)"

if grep -q '^CONFIG_BCMDHD=y' "$OBJ_DIR/.config"; then
	note "warning: target kernel has bcmdhd built in; do not load these modules alongside it"
fi

detect_arch() {
	local cfg="$OBJ_DIR/.config" arch sym

	for arch in arm64 arm x86 riscv powerpc s390 mips loongarch; do
		case "$arch" in
		arm64) sym=ARM64 ;;
		arm) sym=ARM ;;
		x86) sym=X86_64 ;;
		riscv) sym=RISCV ;;
		powerpc) sym=PPC64 ;;
		s390) sym=S390 ;;
		mips) sym=MIPS ;;
		loongarch) sym=LOONGARCH ;;
		esac
		if grep -q "^CONFIG_${sym}=y" "$cfg"; then
			printf '%s\n' "$arch"
			return 0
		fi
	done

	# CONFIG_X86_64=n with CONFIG_X86_32=y
	grep -q '^CONFIG_X86_32=y' "$cfg" && {
		printf 'x86\n'
		return 0
	}

	return 1
}

ARCH_EXPLICIT=0
if [ -n "$ARCH_ARG" ]; then
	ARCH_TARGET=$ARCH_ARG
	ARCH_EXPLICIT=1
else
	ARCH_TARGET=$(detect_arch) ||
		die "cannot detect target arch from $OBJ_DIR/.config; pass -a ARCH"
fi

pick_cross() {
	local candidate
	for candidate in "$@"; do
		if command -v "${candidate}gcc" >/dev/null 2>&1; then
			printf '%s\n' "$candidate"
			return 0
		fi
	done
	return 1
}

host_arch=$(uname -m)
case "$ARCH_TARGET" in
arm64) native_arches="aarch64 arm64" ;;
arm) native_arches="arm armv7l armv6l" ;;
x86) native_arches="x86_64 amd64 i686 i386" ;;
riscv) native_arches="riscv64 riscv32" ;;
*) native_arches="$ARCH_TARGET" ;;
esac

is_native=0
for a in $native_arches; do
	[ "$host_arch" = "$a" ] && is_native=1
done

# Do not force ARCH for a native build: distribution header trees are
# read-only and kbuild tries to re-prepare them when ARCH is overridden.
if [ "$is_native" -eq 1 ] && [ "$ARCH_EXPLICIT" -eq 0 ] && [ -z "$CROSS_ARG" ]; then
	MAKE_ARCH=
	CROSS_COMPILE_ARG=
else
	MAKE_ARCH=$ARCH_TARGET
	if [ -n "$CROSS_ARG" ]; then
		CROSS_COMPILE_ARG=$CROSS_ARG
	elif [ "$is_native" -eq 1 ]; then
		CROSS_COMPILE_ARG=
	else
		case "$ARCH_TARGET" in
		arm64)
			CROSS_COMPILE_ARG=$(pick_cross aarch64-linux-gnu- \
				aarch64-none-linux-gnu- aarch64-linux-android-) ||
				die "no aarch64 cross compiler found; pass -c CROSS_COMPILE"
			;;
		arm)
			CROSS_COMPILE_ARG=$(pick_cross arm-linux-gnueabihf- \
				arm-none-linux-gnueabihf- arm-linux-gnueabi-) ||
				die "no arm cross compiler found; pass -c CROSS_COMPILE"
			;;
		x86)
			CROSS_COMPILE_ARG=$(pick_cross i686-linux-gnu-) ||
				die "no i686 cross compiler found; pass -c CROSS_COMPILE"
			;;
		*)
			die "set CROSS_COMPILE for arch $ARCH_TARGET"
			;;
		esac
	fi
fi

MAKE_ARGS=(-C "$KERNEL_DIR")
[ -n "$MAKE_ARCH" ] && MAKE_ARGS+=(ARCH="$MAKE_ARCH")
[ -n "$CROSS_COMPILE_ARG" ] && MAKE_ARGS+=(CROSS_COMPILE="$CROSS_COMPILE_ARG")
[ -n "$OUT_DIR" ] && MAKE_ARGS+=(O="$OUT_DIR")

if [ ! -f "$OBJ_DIR/Module.symvers" ]; then
	if [ "$AUTO_PREPARE" -eq 0 ]; then
		die "Module.symvers missing in $OBJ_DIR; build that kernel first"
	fi
	note "Module.symvers missing; building kernel (this can take a while)"
	make "${MAKE_ARGS[@]}" -j"$JOBS" vmlinux modules ||
		die "kernel build failed"
	[ -f "$OBJ_DIR/Module.symvers" ] ||
		die "kernel build did not produce $OBJ_DIR/Module.symvers"
fi

if [ "$BUS_ARG" = all ]; then
	BUS_LIST=(pcie sdio usb)
else
	BUS_LIST=("$BUS_ARG")
fi

note "kernel:  $KERNEL_DIR${OUT_DIR:+ (O=$OBJ_DIR)}"
note "arch:    ${MAKE_ARCH:-native}${CROSS_COMPILE_ARG:+ ($CROSS_COMPILE_ARG)}"
note "output:  $DRIVER_DIR"
note "buses:   ${BUS_LIST[*]}"

# Drop objects built for another variant; kbuild tracks flag changes, but a
# stale .ko from a previous run must not be mistaken for this build's output.
make "${MAKE_ARGS[@]}" M="$SRC_DIR" clean >/dev/null 2>&1 || true
rm -f "$SRC_DIR"/bcmdhd_*.ko "$SRC_DIR"/dhd_static_buf_*.ko

for bus in "${BUS_LIST[@]}"; do
	cfg=$(printf '%s' "$bus" | tr '[:lower:]' '[:upper:]')
	note "building bcmdhd_${bus}"
	# shellcheck disable=SC2086
	make "${MAKE_ARGS[@]}" M="$SRC_DIR" \
		CONFIG_AP6XXX=m CONFIG_BCMDHD_"$cfg"=y ${BCMDHD_MAKE_ARGS:-} \
		-j"$JOBS" modules || die "module build failed ($bus)"
	for mod in "bcmdhd_${bus}" "dhd_static_buf_${bus}"; do
		[ -f "$SRC_DIR/$mod.ko" ] || die "$mod.ko was not produced ($bus)"
	done
done

note "built:"
for bus in "${BUS_LIST[@]}"; do
	for mod in "bcmdhd_${bus}" "dhd_static_buf_${bus}"; do
		vermagic=
		if command -v modinfo >/dev/null 2>&1; then
			vermagic=$(modinfo -F vermagic "$SRC_DIR/$mod.ko" 2>/dev/null)
		fi
		printf '  %s/%s.ko%s\n' "$SRC_DIR" "$mod" "${vermagic:+ ($vermagic)}"
	done
done
