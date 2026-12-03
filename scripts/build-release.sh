#!/bin/sh
set -eu
node <<'NODE'
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const files = [
  "index.html",
  "account.html",
  "workspace.html",
  "area-sala-live-preview.html",
  "staff.html",
  "cash-preview.html",
  "manager-preview.html",
  "manager-menu-preview.html",
  "staff-access.html",
  "assets/hero-bg.jpg",
  "assets/logo-header.png",
  "assets/logo-hero.png",
  "assets/logo-hero.svg",
  "assets/logo-optimized.svg",
  "assets/logo.svg",
  "assets/manager-menu.css",
  "assets/manager-menu.js",
  "assets/navigation.css",
  "assets/navigation.js",
  "assets/operations-completion.css",
  "assets/operations-design.css",
  "assets/style.css",
  "assets/homelywood-design-v4.css"
];
const root = 'release-public';
assert(!fs.existsSync(root), 'Output directory already exists');
fs.mkdirSync(path.join(root, 'assets'), {recursive:true});
for (const name of files) {
  assert(fs.statSync(name).isFile(), name);
  const target = path.join(root,name);
  fs.copyFileSync(name,target);
  assert(fs.readFileSync(name).equals(fs.readFileSync(target)), 'Copy mismatch: '+name);
}
assert.equal(fs.readdirSync(root).length,10);
assert.equal(fs.readdirSync(path.join(root,'assets')).length,14);
console.log('Release allowlist verified: '+files.length+' files');
NODE
