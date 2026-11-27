#!/bin/zsh
# Bizen のリリースを手伝うスクリプト
#
#   scripts/release.sh tag              main の最新に、いまのバージョンのタグ（v0.0.0）を付けてプッシュする
#   scripts/release.sh archive          arm64 版と Intel（x86_64）版の Archive を作り、Xcode の Organizer で開く
#   scripts/release.sh zip <arm64|x86_64>
#                                       ~/Downloads に書き出した Bizen.app を確かめて zip にする
#
# 署名と公証は、Xcode の Organizer の「Distribute App」で行う（このスクリプトでは行わない）。
# 手順の全体は RELEASING.md を見る。

set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$REPO/Bizen.xcodeproj"
SCHEME="Bizen"
ARCHIVE_DIR="$HOME/Desktop"
EXPORT_DIR="$HOME/Downloads"

error() { print -u2 "エラー: $*"; exit 1; }

# プロジェクトに書かれているバージョン（MARKETING_VERSION）
project_version() {
  xcodebuild -project "$PROJECT" -target "$SCHEME" -configuration Release -showBuildSettings 2>/dev/null \
    | awk -F' = ' '!found && /^ *MARKETING_VERSION = / { print $2; found = 1 }'
}

VERSION="$(project_version)"
[[ -n "$VERSION" ]] || error "プロジェクトのバージョンを読み取れませんでした。"

# main にいて、手元に変更がなく、GitHub の main と同じであること
check_main() {
  cd "$REPO"
  [[ "$(git branch --show-current)" == "main" ]] || error "main ブランチで実行してください（git switch main）。"
  [[ -z "$(git status --porcelain)" ]] || error "コミットしていない変更があります（git status で確かめてください）。"
  git fetch --quiet origin main
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] \
    || error "GitHub の main と同じではありません（git pull で取り込んでください）。"
}

cmd_tag() {
  check_main
  local tag="v$VERSION"
  if git rev-parse --quiet --verify "refs/tags/$tag" >/dev/null; then
    [[ "$(git rev-parse "$tag^{commit}")" == "$(git rev-parse HEAD)" ]] \
      || error "$tag は別のコミットに付いています。バージョンを上げ忘れていないか確かめてください。"
    print "$tag はもう main の最新に付いています。"
  else
    git tag "$tag"
    print "$tag を付けました。"
  fi
  git push origin "$tag"
}

cmd_archive() {
  check_main
  local tag="v$VERSION"
  [[ "$(git rev-parse --quiet --verify "$tag^{commit}" 2>/dev/null)" == "$(git rev-parse HEAD)" ]] \
    || error "main の最新に $tag が付いていません。先に scripts/release.sh tag を実行してください。"
  local arch
  for arch in arm64 x86_64; do
    local archive="$ARCHIVE_DIR/Bizen-$VERSION-$arch.xcarchive"
    print "\n== $arch 版の Archive を作っています: $archive"
    rm -rf "$archive"
    xcodebuild archive -quiet -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
      -archivePath "$archive" ARCHS="$arch" EXCLUDED_ARCHS=
  done
  print "\nArchive ができました。Organizer で開くので、1 つずつ「Distribute App」で $EXPORT_DIR に書き出し、"
  print "そのたびに scripts/release.sh zip <arm64|x86_64> を実行してください。"
  open "$ARCHIVE_DIR/Bizen-$VERSION-arm64.xcarchive"
  open "$ARCHIVE_DIR/Bizen-$VERSION-x86_64.xcarchive"
}

cmd_zip() {
  local arch="${1:-}"
  [[ "$arch" == "arm64" || "$arch" == "x86_64" ]] || error "使い方: scripts/release.sh zip <arm64|x86_64>"
  local app="$EXPORT_DIR/Bizen.app"
  [[ -d "$app" ]] || error "$app がありません。Organizer の「Distribute App」で $EXPORT_DIR に書き出してください。"

  local archs app_version zip
  archs="$(lipo -archs "$app/Contents/MacOS/Bizen")"
  [[ "$archs" == "$arch" ]] || error "書き出した Bizen.app は「$archs」用です（$arch 用ではありません）。"
  app_version="$(defaults read "$app/Contents/Info" CFBundleShortVersionString)"
  [[ "$app_version" == "$VERSION" ]] \
    || error "書き出した Bizen.app のバージョンは $app_version です（プロジェクトは $VERSION）。"

  zip="$EXPORT_DIR/Bizen-$VERSION-$arch.zip"
  rm -f "$zip"
  ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
  rm -rf "$app"   # 次に書き出す、もう一方の版と取り違えないように消す
  print "$zip を作りました（$(du -h "$zip" | cut -f1)）。"
}

case "${1:-}" in
  tag) cmd_tag ;;
  archive) cmd_archive ;;
  zip) shift; cmd_zip "$@" ;;
  *) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
