#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="Voxtype Local Dev"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

if security find-identity -v -p codesigning 2>/dev/null | grep -q "\"$CERT_NAME\""; then
  echo "✅ 检测到已有证书 \"$CERT_NAME\"，直接执行重签并安装。"
else
  echo "=== 正在生成本地自签代码签名证书：$CERT_NAME ==="
  cat > "$TMP_DIR/cert.cfg" << EOF
[ req ]
default_bits       = 2048
distinguished_name = dn
prompt             = no
x509_extensions    = codesign_ext

[ dn ]
CN = $CERT_NAME

[ codesign_ext ]
keyUsage         = digitalSignature
extendedKeyUsage = codeSigning
basicConstraints = critical, CA:false
EOF

  openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$TMP_DIR/key.pem" \
    -out "$TMP_DIR/cert.pem" \
    -days 3650 \
    -config "$TMP_DIR/cert.cfg" 2>/dev/null

  openssl pkcs12 -export \
    -inkey "$TMP_DIR/key.pem" \
    -in "$TMP_DIR/cert.pem" \
    -out "$TMP_DIR/cert.p12" \
    -passout pass:voxtype_local 2>/dev/null

  echo "=== 正在导入登录钥匙串并设为信任（可能需要输入一次 Mac 登录密码）==="
  security import "$TMP_DIR/cert.p12" -k ~/Library/Keychains/login.keychain-db -P voxtype_local -T /usr/bin/codesign
  security add-trusted-cert -d -r trustRoot -p codeSign -k ~/Library/Keychains/login.keychain-db "$TMP_DIR/cert.pem"
fi

echo "=== 验证证书 ==="
security find-identity -v -p codesigning | grep "$CERT_NAME"

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
echo "=== 正在用 \"$CERT_NAME\" 重新签名 Voxtype.app 并同步到 /Applications ==="
codesign --force --deep --sign "$CERT_NAME" "$ROOT_DIR/dist/Voxtype.app"
rm -rf /Applications/Voxtype.app
cp -R "$ROOT_DIR/dist/Voxtype.app" /Applications/Voxtype.app

echo "✅ 完成！以后每次升级 Voxtype.app 都将使用固定证书签名，不再重置 macOS 27.3 权限。"
