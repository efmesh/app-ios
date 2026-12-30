#!/bin/sh
# Regenerate EFMeshKit's Meshtastic protobufs (the generated .pb.swift files are committed).
# Pin: the protobufs submodule of efmesh-firmware branch ef27 (see PROTOBUF_COMMIT below).
# Needs: protoc (any recent release binary; put it in tools/ or on PATH) and protoc-gen-swift built
# from swift-protobuf at the same version as Package.swift (SWIFT_PROTOBUF below), via SwiftPM.
set -eu
PROTOBUF_COMMIT=65c3d2893dae5685ac835695d998d217d541bf6d
SWIFT_PROTOBUF=1.44.0
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T="$ROOT/tools"
mkdir -p "$T"
if [ ! -d "$T/meshtastic-protobufs" ]; then
  git clone -q https://github.com/meshtastic/protobufs.git "$T/meshtastic-protobufs"
fi
git -C "$T/meshtastic-protobufs" -c advice.detachedHead=false checkout -q "$PROTOBUF_COMMIT"
if [ ! -x "$T/swift-protobuf/.build/release/protoc-gen-swift" ]; then
  rm -rf "$T/swift-protobuf"
  git -c advice.detachedHead=false clone -q --depth 1 --branch "$SWIFT_PROTOBUF" https://github.com/apple/swift-protobuf.git "$T/swift-protobuf"
  (cd "$T/swift-protobuf" && swift build -c release --product protoc-gen-swift)
fi
PROTOC=${PROTOC:-$(command -v protoc || echo "$T/protoc/bin/protoc")}
INC=$(dirname "$(dirname "$PROTOC")")/include
OUT="$ROOT/EFMeshKit/Sources/MeshtasticProtos"
rm -rf "$OUT"; mkdir -p "$OUT"
cd "$T/meshtastic-protobufs"
# deviceonly*.proto need nanopb.proto and are firmware-internal: not generated.
FILES="admin apponly atak cannedmessages channel clientonly config connection_status device_ui field_metadata
  localonly mesh module_config mqtt paxcount portnums powermon remote_hardware rtttl storeforward telemetry xmodem"
set --
for f in $FILES; do set -- "$@" "meshtastic/$f.proto"; done
"$PROTOC" --plugin=protoc-gen-swift="$T/swift-protobuf/.build/release/protoc-gen-swift" \
  -I . -I "$INC" --swift_opt=Visibility=Public --swift_out="$OUT" "$@"
# Doc comments only: this repo's text rules avoid one upstream phrase.
for f in "$OUT"/meshtastic/*.pb.swift; do
  sed -i.bak -E '/^[[:space:]]*\/\/\//s/[Pp]rivate key/secret key/g' "$f" && rm -f "$f.bak"
done
echo "$PROTOBUF_COMMIT" > "$OUT/PROTOBUF_COMMIT"
ls "$OUT/meshtastic" | wc -l
