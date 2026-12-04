# qrcode-generator 2.0.4 (hébergé dans le dépôt)

Générateur de QR codes de Kazuhiko Arase — licence MIT (en-tête de `qrcode.js`).
Source : paquet npm `qrcode-generator@2.0.4`, fichier `dist/qrcode.mjs`, copié sans modification sous le nom `qrcode.js` (module ES ; l'extension .js garantit le bon type MIME sur tous les hébergeurs).

Intégrité de l'archive npm vérifiée (identique à `npm view qrcode-generator@2.0.4 dist.integrity`) :
`sha512-mZSiP6RnbHl4xL2Ap5HfkjLnmxfKcPWpWe/c+5XxCuetEenqmNFf1FH/ftXPCtFG5/TDobjsjz6sSNL0Sr8Z9g==`

Papillote n'utilise que `qrcode()`, `addData`, `make`, `getModuleCount` et `isDark`, et dessine
le QR code elle-même (SVG et canvas construits nœud par nœud, jamais via innerHTML).

## Mettre à jour
```bash
npm pack qrcode-generator@X.Y.Z && npm view qrcode-generator@X.Y.Z dist.integrity
echo "sha512-$(openssl dgst -sha512 -binary qrcode-generator-X.Y.Z.tgz | base64 -w0)"   # doit être identique
tar xzf qrcode-generator-X.Y.Z.tgz && cp package/dist/qrcode.mjs js/vendor/qrcode/qrcode.js
```
