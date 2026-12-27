#!/bin/bash
# Publish a build to an OTA feed: upload the zip as a GitHub release asset,
# add it to the feed JSON and push the feed.
# Usage: release.sh [--draft] <feed> <zip> [extra_assets...]
#        release.sh [--draft] <feed> <build log> <source tree>
set -e

IS_DRAFT=false
if [ "${1:-}" = "--draft" ]; then
	IS_DRAFT=true
	shift
fi

USAGE="usage: release.sh [--draft] <feed> <zip> [extra_assets...] | <feed> <build log> <source tree>"
FEED=${1:?$USAGE}
ZIP=${2:?$USAGE}
REPO=a9y18qlte-open/OTA

case "$ZIP" in
*.zip)
	shift 2
	EXTRA_ASSETS=("$@")
	;;
*)
	LOG=$ZIP
	ZIP=$(grep -a -o 'Package Complete: .*' "$LOG" | tail -n 1 | sed 's/^Package Complete: //; s/\r$//')
	[ -n "$ZIP" ] || { echo "$LOG: no \"Package Complete:\" line" >&2; exit 1; }
	case "$ZIP" in
	/*) ;;
	*) ZIP="${3:?$USAGE}/$ZIP" ;;
	esac
	shift 3 2>/dev/null || shift $#
	EXTRA_ASSETS=("$@")
	;;
esac
[ -f "$ZIP" ] || { echo "$ZIP: not found" >&2; exit 1; }
ZIP=$(realpath "$ZIP")
cd "$(dirname "$0")"

git pull -q --ff-only

NAME=$(basename "$ZIP")
DEVICE=$(echo "$NAME" | sed -E 's/.*-(UNOFFICIAL|OFFICIAL|NIGHTLY|EXPERIMENTAL)-(.+)\.zip$/\2/')

# Extract metadata from the OTA package
META=$(unzip -p "$ZIP" META-INF/com/android/metadata 2>/dev/null || true)
STAMP=$(echo "$META" | sed -n 's/^post-timestamp=//p')
[ -n "$STAMP" ] || { echo "$NAME: no post-timestamp in the zip metadata" >&2; exit 1; }

SDK_LEVEL=$(echo "$META" | sed -n 's/^post-sdk-level=//p')
SEC_PATCH=$(echo "$META" | sed -n 's/^post-security-patch-level=//p')

case "$SDK_LEVEL" in
37) ANDROID_VER="17" ;;
36) ANDROID_VER="16" ;;
35) ANDROID_VER="15" ;;
34) ANDROID_VER="14" ;;
*)
	case "$FEED" in
	lineage-24*) ANDROID_VER="17" ;;
	lineage-23*) ANDROID_VER="16" ;;
	lineage-22*) ANDROID_VER="15" ;;
	*) ANDROID_VER="$SDK_LEVEL" ;;
	esac
	;;
esac

case "$FEED" in
lineage-24*)
	SRC_DEFAULT="/home/thongnguyen1809/lineage-24.0"
	;;
lineage-23*)
	SRC_DEFAULT="/home/thongnguyen1809/lineage-23.2"
	[ -d "$SRC_DEFAULT" ] || SRC_DEFAULT="/mnt/disks/extra/trees/lineage-23.2"
	;;
lineage-22*)
	SRC_DEFAULT="/home/thongnguyen1809/lineage-22.2"
	[ -d "$SRC_DEFAULT" ] || SRC_DEFAULT="/home/thongnguyen1809/lineage-22"
	;;
*)
	SRC_DEFAULT="/home/thongnguyen1809/lineage-22"
	;;
esac

SRC_TREE="${SRC_DIR:-${SRC:-$SRC_DEFAULT}}"
[ -d "$SRC_TREE" ] || SRC_TREE="$SRC_DEFAULT"

DEV_REPO="$SRC_TREE/device/samsung/$DEVICE"
KERNEL_REPO="$SRC_TREE/kernel/samsung/$DEVICE"
VENDOR_REPO="$SRC_TREE/vendor/samsung/$DEVICE"

DEV_HASH=""
DEV_FULL=""
KERNEL_HASH=""
KERNEL_FULL=""
VENDOR_HASH=""
VENDOR_FULL=""

if [ -e "$DEV_REPO/.git" ]; then
	DEV_HASH=$(git -C "$DEV_REPO" rev-parse --short HEAD 2>/dev/null || true)
	DEV_FULL=$(git -C "$DEV_REPO" rev-parse HEAD 2>/dev/null || true)
fi
if [ -e "$KERNEL_REPO/.git" ]; then
	KERNEL_HASH=$(git -C "$KERNEL_REPO" rev-parse --short HEAD 2>/dev/null || true)
	KERNEL_FULL=$(git -C "$KERNEL_REPO" rev-parse HEAD 2>/dev/null || true)
fi
if [ -e "$VENDOR_REPO/.git" ]; then
	VENDOR_HASH=$(git -C "$VENDOR_REPO" rev-parse --short HEAD 2>/dev/null || true)
	VENDOR_FULL=$(git -C "$VENDOR_REPO" rev-parse HEAD 2>/dev/null || true)
fi

FEED_VER=$(echo "$FEED" | sed 's/^lineage-//')
JSON_FILE="$FEED/$DEVICE.json"

ZIP_SHA=$(sha256sum "$ZIP" | awk '{print $1}')

if [ -n "$DEV_HASH" ]; then
	BASE_VER="${FEED_VER}.${DEV_HASH}"
	BASE_TAG="$FEED-$(date -u -d "@$STAMP" +%Y%m%d)-${DEV_HASH}"

	IDX=1
	while true; do
		if [ $IDX -eq 1 ]; then
			CUR_VER="$BASE_VER"
			CUR_TAG="$BASE_TAG"
		else
			CUR_VER="${BASE_VER}-${IDX}"
			CUR_TAG="${BASE_TAG}-${IDX}"
		fi

		COLLISION=false
		if [ -f "$JSON_FILE" ]; then
			if python3 -c "
import json, sys
data = json.load(open('$JSON_FILE'))
target_ver = '$CUR_VER'
zip_id = '$ZIP_SHA'
for b in (data.get('response', []) if isinstance(data, dict) else data):
    f0 = b['files'][0] if 'files' in b else b
    if b.get('version') == target_ver and f0.get('id', f0.get('sha256')) != zip_id:
        sys.exit(1)
sys.exit(0)
" 2>/dev/null; then
				:
			else
				COLLISION=true
			fi
		fi

		if [ "$COLLISION" = false ]; then
			if gh release view "$CUR_TAG" -R "$REPO" >/dev/null 2>&1; then
				ZIP_SIZE=$(stat -c %s "$ZIP")
				GH_ASSET_SIZE=$(gh release view "$CUR_TAG" -R "$REPO" --json assets -q ".assets[] | select(.name==\"$NAME\") | .size" 2>/dev/null || true)
				if [ -n "$GH_ASSET_SIZE" ] && [ "$GH_ASSET_SIZE" -eq "$ZIP_SIZE" ]; then
					COLLISION=false
				else
					COLLISION=true
				fi
			fi
		fi

		if [ "$COLLISION" = true ]; then
			IDX=$((IDX + 1))
		else
			VERSION_STR="$CUR_VER"
			TAG="$CUR_TAG"
			break
		fi
	done
else
	TAG="$FEED-$(date -u -d "@$STAMP" +%Y%m%d-%H%M)"
	VERSION_STR=""
fi
URL="https://github.com/$REPO/releases/download/$TAG/$NAME"

NOTES_TMP=$(mktemp)
cat > "$NOTES_TMP" << EOF
## LineageOS $FEED_VER for Samsung Galaxy A9 (2018) (\`$DEVICE\`)

- **ROM Version**: \`${VERSION_STR:-$FEED_VER}\`
- **Build Date**: $(date -u -d "@$STAMP" +%Y-%m-%d)
- **Build Time**: $(date -u -d "@$STAMP" '+%H:%M:%S UTC')
- **Build UTC Timestamp**: \`$STAMP\`
- **Android Version**: $ANDROID_VER
EOF

if [ -n "$SEC_PATCH" ]; then
	echo "- **Security Patch**: $SEC_PATCH" >> "$NOTES_TMP"
fi

cat >> "$NOTES_TMP" << EOF

### Source Repositories
EOF

if [ -n "$DEV_HASH" ]; then
	echo "- **Device Tree**: [\`$DEV_HASH\`](https://github.com/a9y18qlte-open/android_device_samsung_$DEVICE/commit/$DEV_FULL)" >> "$NOTES_TMP"
fi
if [ -n "$KERNEL_HASH" ]; then
	echo "- **Kernel Tree**: [\`$KERNEL_HASH\`](https://github.com/a9y18qlte-open/android_kernel_samsung_$DEVICE/commit/$KERNEL_FULL)" >> "$NOTES_TMP"
fi
if [ -n "$VENDOR_HASH" ]; then
	echo "- **Vendor Tree**: [\`$VENDOR_HASH\`](https://github.com/a9y18qlte-open/android_vendor_samsung_$DEVICE/commit/$VENDOR_FULL)" >> "$NOTES_TMP"
fi

# Changelog since the previous published (non-draft) release of this feed (its notes link the full SHAs)
PREV_TAG=$(gh api "repos/$REPO/releases?per_page=50" -q '.[] | select(.draft | not) | .tag_name' 2>/dev/null |
	grep -E "^$FEED-[0-9]{8}" | grep -vxF "$TAG" | head -n 1 || true)
PREV_NOTES=""
[ -n "$PREV_TAG" ] && PREV_NOTES=$(gh api "repos/$REPO/releases/tags/$PREV_TAG" -q .body 2>/dev/null || true)

changelog() { # <title> <repo dir> <github repo name> <new full sha>
	local old log compare_json status sha_len
	[ -n "$4" ] || return 0
	old=$(echo "$PREV_NOTES" | grep -o "android_$3/commit/[0-9a-f]\{40\}" | head -n 1 | sed 's|.*/||')
	[ -n "$old" ] || return 0
	echo "" >> "$NOTES_TMP"
	echo "#### $1" >> "$NOTES_TMP"
	if [ "$old" = "$4" ]; then
		echo "No changes since \`$PREV_TAG\`." >> "$NOTES_TMP"
	elif git -C "$2" cat-file -e "$old^{commit}" 2>/dev/null && git -C "$2" merge-base --is-ancestor "$old" "$4" 2>/dev/null; then
		if log=$(git -C "$2" log --no-merges --format='- `%h` - %s' "$old..$4" 2>/dev/null | head -n 100) && [ -n "$log" ]; then
			echo "$log" >> "$NOTES_TMP"
		else
			echo "No non-merge changes since \`$PREV_TAG\`." >> "$NOTES_TMP"
		fi
	elif compare_json=$(gh api "repos/a9y18qlte-open/android_$3/compare/$old...$4" 2>/dev/null); then
		status=$(echo "$compare_json" | jq -r '.status // ""')
		sha_len=7
		[[ "$3" == kernel_* ]] && sha_len=9
		if [ "$status" = "identical" ]; then
			echo "No changes since \`$PREV_TAG\`." >> "$NOTES_TMP"
		elif [ "$status" = "ahead" ]; then
			log=$(echo "$compare_json" | jq -r --argjson n "$sha_len" '.commits | reverse[] | select((.parents | length) <= 1) | "- `\(.sha[0:$n])` - \(.commit.message | split("\n")[0])"' | head -n 100)
			if [ -n "$log" ]; then
				echo "$log" >> "$NOTES_TMP"
			else
				echo "No non-merge changes since \`$PREV_TAG\`." >> "$NOTES_TMP"
			fi
		else
			echo "Not available (\`${old:0:9}\` is not an ancestor of the build)." >> "$NOTES_TMP"
		fi
	else
		echo "Not available (\`${old:0:9}\` is missing locally and GitHub compare failed)." >> "$NOTES_TMP"
	fi
}

if [ -n "$PREV_NOTES" ]; then
	echo "" >> "$NOTES_TMP"
	echo "### Changelog since \`$PREV_TAG\`" >> "$NOTES_TMP"
	changelog "Device Tree" "$DEV_REPO" "device_samsung_$DEVICE" "$DEV_FULL"
	changelog "Kernel Tree" "$KERNEL_REPO" "kernel_samsung_$DEVICE" "$KERNEL_FULL"
	changelog "Vendor Tree" "$VENDOR_REPO" "vendor_samsung_$DEVICE" "$VENDOR_FULL"
fi

cat >> "$NOTES_TMP" << EOF

### Assets
- \`$NAME\`: Signed LineageOS $FEED_VER ROM OTA package
EOF

for extra in "${EXTRA_ASSETS[@]}"; do
	if [ -f "$extra" ]; then
		case "$(basename "$extra")" in
		*BakaSU*4.19*)
			echo "- \`$(basename "$extra")\`: BakaSU + SUSFS v2.3.0 AnyKernel3 installer for Linux 4.19" >> "$NOTES_TMP"
			echo "  - **BakaSU Manager**: [Download (\`Manager-release.zip\`)](https://nightly.link/Baka-SU/BakaSU/workflows/build-manager/main/Manager-release.zip) | [Telegram](https://t.me/BakaSU_Grp/4)" >> "$NOTES_TMP"
			;;
		*BakaSU*)
			echo "- \`$(basename "$extra")\`: BakaSU + SUSFS v2.3.0 AnyKernel3 installer for Linux 4.4" >> "$NOTES_TMP"
			echo "  - **BakaSU Manager**: [Download (\`Manager-release.zip\`)](https://nightly.link/Baka-SU/BakaSU/workflows/build-manager/main/Manager-release.zip) | [Telegram](https://t.me/BakaSU_Grp/4)" >> "$NOTES_TMP"
			;;
		*KernelSU*|*AnyKernel3*)
			echo "- \`$(basename "$extra")\`: KernelSU-Next AnyKernel3 installer for Linux 4.4" >> "$NOTES_TMP"
			;;
		*)
			echo "- \`$(basename "$extra")\`" >> "$NOTES_TMP"
			;;
		esac
	fi
done

git pull -q --ff-only

CREATE_FLAGS=()
$IS_DRAFT && CREATE_FLAGS+=(--draft)

if gh release view "$TAG" -R "$REPO" >/dev/null 2>&1; then
	gh release upload "$TAG" "$ZIP" -R "$REPO" --clobber
	gh release edit "$TAG" -R "$REPO" --notes-file "$NOTES_TMP" "${CREATE_FLAGS[@]}"
else
	gh release create "$TAG" "$ZIP" -R "$REPO" --title "$TAG" --notes-file "$NOTES_TMP" "${CREATE_FLAGS[@]}"
fi
rm -f "$NOTES_TMP"

for extra in "${EXTRA_ASSETS[@]}"; do
	if [ -f "$extra" ]; then
		echo "Uploading extra release asset: $extra"
		gh release upload "$TAG" "$extra" -R "$REPO" --clobber
	fi
done

if $IS_DRAFT; then
	echo "Draft release created: $TAG (skipped updating $FEED/$DEVICE.json feed for draft release)"
	echo "To promote to live OTA update, run: ./publish_draft.sh $TAG"
	exit 0
fi

# The feed must only list a build once its download works
for i in {1..10}; do
	if curl -sfIL -o /dev/null "$URL"; then
		break
	fi
	if [ $i -eq 10 ]; then
		echo "$URL is not downloadable" >&2
		exit 1
	fi
	sleep 2
done

if [ -n "$VERSION_STR" ]; then
	python3 -I ota_json.py "$ZIP" "$FEED/$DEVICE.json" "$URL" "$VERSION_STR"
else
	python3 -I ota_json.py "$ZIP" "$FEED/$DEVICE.json" "$URL"
fi

git add "$FEED/$DEVICE.json"
git commit -q -m "$FEED: Add $NAME"
git push -q
echo "Published $TAG"
