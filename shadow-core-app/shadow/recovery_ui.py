"""Embedded pure-white Recovery Portal UI (no external assets)."""
from __future__ import annotations

RECOVERY_HTML = r"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>VexelShadowCore — Recovery Portal</title>
<link rel="preconnect" href="https://fonts.googleapis.com"><link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link href="https://fonts.googleapis.com/css2?family=Anton&family=Space+Grotesk:wght@400;500;600;700&display=swap" rel="stylesheet">
<style>
:root{--bg:#FFFFFF;--card:#F8FAFC;--border:#E2E8F0;--ink:#0F172A;--muted:#64748B;--soft:#94A3B8;--green:#16A34A;--green-bg:#F0FDF4;--amber:#D97706;--amber-bg:#FFFBEB;--red:#DC2626;--blue:#2563EB;--blue-bg:#EFF6FF}
*{box-sizing:border-box}
html,body{margin:0;padding:0;background:#FFFFFF;color:#0F172A;font-family:"Segoe UI",system-ui,-apple-system,Roboto,Arial,sans-serif;font-size:14px;line-height:1.45}
button,input,select{font-family:inherit;font-size:13px}
button{cursor:pointer}
.hidden{display:none!important}
.mono{font-family:ui-monospace,SFMono-Regular,Consolas,monospace}
/* layout */
.topbar{display:flex;align-items:center;gap:12px;padding:14px 22px;background:#FFFFFF;border-bottom:1px solid #E2E8F0;position:sticky;top:0;z-index:20}
.logo{width:34px;height:34px;border-radius:10px;background:#0F172A;color:#FFFFFF;display:grid;place-items:center;font-weight:800;font-size:15px;letter-spacing:-.5px}
.brand b{font-size:16px;letter-spacing:-.2px;display:block}
.brand small{display:block;color:#64748B;font-size:11px;margin-top:1px}
.top-actions{margin-left:auto;display:flex;align-items:center;gap:8px}
.page{max-width:1440px;margin:0 auto;padding:20px 22px 40px}
.btn{border:1px solid #E2E8F0;background:#F8FAFC;color:#0F172A;border-radius:10px;padding:9px 13px;font-weight:600;transition:.15s}
.btn:hover{background:#F1F5F9;border-color:#CBD5E1}
.btn.primary{background:#0F172A;color:#FFFFFF;border-color:#0F172A}
.btn.primary:hover{background:#1E293B}
.btn.green{background:#16A34A;color:#FFFFFF;border-color:#16A34A}
.btn.green:hover{background:#15803D}
.btn.ghost{background:#FFFFFF}
.btn.sm{padding:6px 9px;font-size:12px;border-radius:8px}
.btn:disabled{opacity:.5;cursor:not-allowed}
input[type=text],input[type=password],input[type=search],select{border:1px solid #E2E8F0;background:#FFFFFF;color:#0F172A;border-radius:10px;padding:9px 11px;outline:none;width:100%}
input:focus,select:focus{border-color:#0F172A;box-shadow:0 0 0 3px rgba(15,23,42,.08)}
.card{background:#F8FAFC;border:1px solid #E2E8F0;border-radius:16px}
/* stat cards */
.stats{display:grid;grid-template-columns:repeat(6,minmax(0,1fr));gap:12px;margin-bottom:16px}
.stat{background:#F8FAFC;border:1px solid #E2E8F0;border-radius:16px;padding:14px 15px;min-width:0}
.stat .k{font-size:11px;font-weight:700;letter-spacing:.06em;text-transform:uppercase;color:#64748B}
.stat .v{font-size:20px;font-weight:700;letter-spacing:-.4px;margin-top:5px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.stat .s{font-size:11px;color:#64748B;margin-top:3px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.savedbar{background:#FFFFFF;border:1px solid #E2E8F0;border-radius:16px;padding:14px 16px;margin-bottom:16px;display:flex;align-items:center;gap:16px;flex-wrap:wrap}
.savedbar .big{font-size:17px;font-weight:700;letter-spacing:-.2px}
.savedbar .sub{color:#64748B;font-size:12px}
.progress{flex:1;min-width:180px;height:10px;background:#E2E8F0;border-radius:999px;overflow:hidden;display:flex}
.progress i{display:block;height:100%;background:#16A34A}
.progress i.proxy{background:#F59E0B}
.layout{display:grid;grid-template-columns:330px minmax(0,1fr);gap:16px;align-items:start}
.side{display:flex;flex-direction:column;gap:14px;position:sticky;top:78px;max-height:calc(100vh - 96px);overflow:auto;padding-right:2px}
.panel{background:#F8FAFC;border:1px solid #E2E8F0;border-radius:16px;padding:14px}
.panel h3{margin:0 0 10px;font-size:12px;letter-spacing:.08em;text-transform:uppercase;color:#64748B}
.src{background:#FFFFFF;border:1px solid #E2E8F0;border-radius:12px;padding:11px 12px;margin-bottom:8px;cursor:pointer;transition:.15s}
.src:hover{border-color:#CBD5E1}
.src.on{border-color:#0F172A;box-shadow:0 0 0 2px rgba(15,23,42,.08)}
.src .name{font-weight:700;font-size:13px;display:flex;align-items:center;gap:6px}
.src .path{font-size:10.5px;color:#64748B;word-break:break-all;margin-top:2px}
.src .meta{display:flex;gap:6px;flex-wrap:wrap;margin-top:8px}
.chip{display:inline-flex;align-items:center;gap:4px;border:1px solid #E2E8F0;background:#F8FAFC;color:#334155;border-radius:999px;padding:2px 7px;font-size:10.5px;font-weight:600;white-space:nowrap}
.chip.green{background:#F0FDF4;border-color:#BBF7D0;color:#15803D}
.chip.amber{background:#FFFBEB;border-color:#FDE68A;color:#B45309}
.chip.blue{background:#EFF6FF;border-color:#BFDBFE;color:#1D4ED8}
.chip.red{background:#FEF2F2;border-color:#FECACA;color:#B91C1C}
.chip.gray{background:#F1F5F9;border-color:#E2E8F0;color:#475569}
.chip.dot::before{content:"";width:6px;height:6px;border-radius:50%;background:currentColor;display:inline-block}
.folder-add{display:flex;gap:6px;margin-bottom:8px}
.folder-item{display:flex;align-items:center;gap:8px;background:#FFFFFF;border:1px solid #E2E8F0;border-radius:10px;padding:8px 9px;margin-bottom:6px;font-size:11.5px}
.folder-item span{flex:1;word-break:break-all}
.events{font-size:11px;color:#475569;max-height:180px;overflow:auto}
.events div{padding:4px 0;border-bottom:1px dashed #E2E8F0}
.events div:last-child{border-bottom:0}
.main{min-width:0}
.panel-head{display:flex;gap:10px;align-items:center;justify-content:space-between;flex-wrap:wrap;margin-bottom:10px}
.panel-head h2{margin:0;font-size:17px;letter-spacing:-.3px}
.panel-head .sub{font-size:12px;color:#64748B;margin-top:2px}
.restore-bar{display:flex;gap:8px;flex-wrap:wrap;align-items:center;background:#FFFFFF;border:1px solid #E2E8F0;border-radius:12px;padding:10px;margin-bottom:10px}
.restore-bar input{flex:1;min-width:220px}
.toolbar{display:flex;gap:8px;flex-wrap:wrap;align-items:center;margin-bottom:10px}
.toolbar input[type=search]{flex:1;min-width:180px;max-width:360px}
.tabs{display:flex;gap:4px;background:#FFFFFF;border:1px solid #E2E8F0;border-radius:10px;padding:3px}
.tabs button{border:0;background:transparent;border-radius:7px;padding:6px 10px;font-size:12px;font-weight:600;color:#64748B}
.tabs button.on{background:#0F172A;color:#FFFFFF}
.tree-wrap{background:#FFFFFF;border:1px solid #E2E8F0;border-radius:12px;overflow:auto;max-height:calc(100vh - 310px);min-height:300px}
table.tree{width:100%;border-collapse:collapse}
table.tree th{position:sticky;top:0;background:#F8FAFC;border-bottom:1px solid #E2E8F0;text-align:left;font-size:10.5px;letter-spacing:.06em;text-transform:uppercase;color:#64748B;padding:8px 10px;z-index:2}
table.tree td{padding:7px 10px;border-bottom:1px solid #F1F5F9;vertical-align:middle;font-size:12.5px}
table.tree tr:hover td{background:#F8FAFC}
.name-cell{display:flex;align-items:center;gap:6px;min-width:0}
.name-cell .nm{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.twisty{width:18px;height:18px;border:0;background:transparent;color:#64748B;font-size:11px;padding:0;display:inline-grid;place-items:center;flex:none}
.twisty:hover{color:#0F172A}
.folder-row .nm{font-weight:600}
.ico{width:20px;height:20px;border-radius:6px;display:inline-grid;place-items:center;font-size:10px;font-weight:700;background:#F1F5F9;color:#475569;flex:none}
.ico.folder{background:#EFF6FF;color:#2563EB}
.ico.full{background:#F0FDF4;color:#16A34A}
.ico.proxy{background:#FFFBEB;color:#B45309}
.muted{color:#64748B}
.size{white-space:nowrap;font-variant-numeric:tabular-nums;color:#334155}
.row-actions{display:flex;gap:4px;justify-content:flex-end;flex-wrap:wrap}
.empty{padding:26px;text-align:center;color:#64748B;font-size:12.5px}
.note{font-size:11.5px;color:#64748B}
.pill-btn{border:1px solid #E2E8F0;background:#FFFFFF;border-radius:8px;padding:4px 7px;font-size:11px;font-weight:600;color:#0F172A}
.pill-btn:hover{background:#F1F5F9}
.pill-btn.green{background:#F0FDF4;border-color:#BBF7D0;color:#15803D}
.pill-btn.amber{background:#FFFBEB;border-color:#FDE68A;color:#B45309}
/* login */
.login-wrap{min-height:100vh;display:grid;place-items:center;padding:24px;background:#FFFFFF}
.login-card{width:100%;max-width:420px;background:#F8FAFC;border:1px solid #E2E8F0;border-radius:20px;padding:28px}
.login-card .big-logo{width:48px;height:48px;border-radius:14px;background:#0F172A;color:#fff;display:grid;place-items:center;font-weight:800;font-size:19px;margin-bottom:14px}
.login-card h1{margin:0 0 4px;font-size:21px;letter-spacing:-.4px}
.login-card p{margin:0 0 16px;color:#64748B;font-size:12.5px}
.field{margin-bottom:11px}
.field label{display:block;font-size:11px;font-weight:700;color:#475569;margin-bottom:5px}
.err{color:#DC2626;font-size:12px;min-height:17px;margin:4px 0 8px}
/* modal */
.modal-back{position:fixed;inset:0;background:rgba(15,23,42,.35);z-index:50;display:grid;place-items:center;padding:18px}
.modal{width:100%;max-width:680px;max-height:88vh;overflow:auto;background:#FFFFFF;border:1px solid #E2E8F0;border-radius:18px;padding:18px;box-shadow:0 20px 60px rgba(15,23,42,.25)}
.modal-head{display:flex;align-items:center;justify-content:space-between;gap:10px;margin-bottom:12px}
.modal-head h3{margin:0;font-size:16px}
.kv{display:grid;grid-template-columns:150px minmax(0,1fr);gap:6px 12px;font-size:12px}
.kv b{color:#64748B;font-weight:600}
.kv span{word-break:break-all}
.thumb{max-width:100%;border-radius:10px;border:1px solid #E2E8F0;background:#fff;display:block;margin:0 auto 12px}
.ver-row{display:flex;align-items:center;gap:8px;padding:8px 0;border-bottom:1px solid #F1F5F9;flex-wrap:wrap}
.ver-row:last-child{border-bottom:0}
/* ---- VexelBox white theme (v4): white dot-grid, ink type, red accent ---- */
body{background:#FFFFFF;background-image:radial-gradient(rgba(20,17,16,.055) 1px,transparent 1px),radial-gradient(900px 360px at 10% -8%,rgba(224,64,42,.07),transparent 60%),radial-gradient(800px 340px at 96% -12%,rgba(240,180,41,.09),transparent 55%);background-size:16px 16px,auto,auto;background-attachment:fixed;font-family:"Space Grotesk","Segoe UI",system-ui,sans-serif;color:#141413;-webkit-font-smoothing:antialiased}
.topbar{background:rgba(255,255,255,.93);backdrop-filter:blur(12px);border-bottom:1px solid #E2E0DA}
.logo{background:#FFFFFF;color:#141413;border:1.5px solid rgba(20,20,19,.14);box-shadow:0 4px 12px rgba(20,20,19,.08);border-radius:11px;width:40px;height:40px}
.brand b{font-family:Anton,Impact,'Arial Narrow Bold',sans-serif;font-weight:400;letter-spacing:.02em;font-size:19px}
.brand small{color:#6B6862}
.btn{border:1.5px solid rgba(20,20,19,.14);background:#FFFFFF;color:#141413;border-radius:10px;box-shadow:0 1px 2px rgba(20,20,19,.05);font-weight:700;display:inline-flex;align-items:center;gap:5px;text-decoration:none}
.btn:hover{background:#FFFFFF;border-color:#141413;transform:translateY(-1px);box-shadow:0 6px 16px rgba(20,20,19,.10)}
.btn.primary{background:#141413;color:#FFFFFF;border-color:#141413}
.btn.primary:hover{background:#262522}
.btn.green{background:#1F7A6B;color:#fff;border-color:#1F7A6B;box-shadow:0 6px 16px rgba(31,122,107,.24)}
.btn.green:hover{background:#155E52;border-color:#155E52;filter:none}
.btn.ghost{background:#FFFFFF}
.btn:disabled{opacity:.45}
input[type=text],input[type=password],input[type=search],select{border:1.5px solid #E2E0DA;border-radius:10px;font-family:inherit;font-weight:500;background:#FFFFFF;color:#141413}
input:focus,select:focus{border-color:#E0402A;box-shadow:0 0 0 4px rgba(224,64,42,.12)}
.panel{background:#FFFFFF;border:1px solid #E2E0DA;border-radius:16px;box-shadow:0 8px 24px rgba(0,0,0,.05)}
.panel h3{color:#6B6862;letter-spacing:.12em;font-weight:700;display:flex;align-items:center;gap:6px}
.stat{background:#FFFFFF;border:1px solid #E2E0DA;border-left:4px solid #E0402A;border-radius:14px;box-shadow:0 8px 24px rgba(0,0,0,.05);transition:.18s}
.stat:nth-child(2){border-left-color:#1F7A6B}.stat:nth-child(3){border-left-color:#F0B429}.stat:nth-child(4){border-left-color:#E0402A}.stat:nth-child(5){border-left-color:#F0B429}.stat:nth-child(6){border-left-color:#141413}
.stat:hover{transform:translateY(-2px);box-shadow:0 12px 28px rgba(20,20,19,.09)}
.stat .k{color:#6B6862;letter-spacing:.09em}
.stat .v{font-family:Anton,Impact,'Arial Narrow Bold',sans-serif;font-weight:400;letter-spacing:.02em}
.stat .s{color:#6B6862}
.savedbar{background:linear-gradient(120deg,#FFFFFF 0%,#FFF9E9 55%,#EFF9F6 100%);border:1px solid #E2E0DA;border-radius:16px;box-shadow:0 8px 24px rgba(0,0,0,.05)}
.savedbar .big{font-weight:700}
.progress{background:#EFEEEA}
.progress i{background:repeating-linear-gradient(135deg,#1F7A6B 0 8px,#2C9482 8px 16px);border-radius:999px}
.progress i.proxy{background:repeating-linear-gradient(135deg,#F0B429 0 8px,#E0402A 8px 16px)}
.src{background:#FAFAF8;border:1px solid #E2E0DA;border-radius:13px}
.src:hover{border-color:rgba(20,20,19,.3);background:#FFFFFF;box-shadow:0 8px 24px rgba(0,0,0,.05);transform:translateY(-1px)}
.src.on{border-color:#141413;background:#FFFFFF;box-shadow:0 0 0 3px rgba(224,64,42,.12)}
.src .path{color:#6B6862}
.chip{border:1px solid #E2E0DA;background:#F7F7F5;color:#33312D;font-weight:700}
.chip.green{background:#E8F5F1;border-color:#A9DAD0;color:#155E52}
.chip.amber{background:#FFF6DC;border-color:#F3D992;color:#7A5600}
.chip.blue{background:#F1F1EE;border-color:#E2E0DA;color:#141413}
.chip.red{background:#FDECE8;border-color:#F3BFB3;color:#B8301D}
.tabs{background:#F7F7F5;border:1px solid #E2E0DA;border-radius:11px;padding:3px}
.tabs button{border-radius:8px;font-weight:700}
.tabs button.on{background:#141413;color:#FFFFFF;box-shadow:0 3px 8px rgba(20,20,19,.2)}
.tree-wrap{border:1px solid #E2E0DA;border-radius:14px}
table.tree th{background:#F7F7F5;border-bottom:1px solid #E2E0DA;letter-spacing:.09em;padding:10px 12px;font-weight:700;color:#6B6862}
table.tree td{padding:8px 12px;border-bottom:1px solid #F1F1EE}
table.tree tbody tr:hover td{background:#FAFAF8}
.pill-btn{border:1px solid #E2E0DA;border-radius:8px;font-weight:700;box-shadow:0 1px 2px rgba(20,20,19,.04);background:#FFFFFF;color:#141413}
.pill-btn:hover{border-color:#141413;background:#FFFFFF;transform:translateY(-1px);box-shadow:0 4px 10px rgba(20,20,19,.08)}
.pill-btn.green{background:#E8F5F1;border-color:#A9DAD0;color:#155E52}
.pill-btn.green:hover{background:#1F7A6B;border-color:#1F7A6B;color:#FFFFFF}
.login-wrap{background:#FFFFFF;background-image:radial-gradient(rgba(20,17,16,.06) 1px,transparent 1px),radial-gradient(760px 420px at 12% 0%,rgba(224,64,42,.10),transparent 60%),radial-gradient(720px 420px at 92% 100%,rgba(240,180,41,.14),transparent 58%);background-size:16px 16px,auto,auto}
.login-card{background:#FFFFFF;border:1.5px solid #E2E0DA;border-radius:24px;box-shadow:0 18px 46px rgba(20,20,19,.14);overflow:hidden}
.login-card .big-logo{background:#FFFFFF;color:#141413;border:1.5px solid rgba(20,20,19,.14);box-shadow:0 10px 24px rgba(20,20,19,.10);border-radius:15px;width:56px;height:56px;font-family:Anton,Impact,'Arial Narrow Bold',sans-serif;font-weight:400;font-size:20px}
.login-card h1{font-family:Anton,Impact,'Arial Narrow Bold',sans-serif;font-weight:400;font-size:28px;letter-spacing:.02em}
.login-card p{color:#6B6862}
.login-card .btn.primary{background:#E0402A;border-color:#E0402A;color:#fff;font-weight:700;box-shadow:0 8px 20px rgba(224,64,42,.26)}
.login-card .btn{width:100%}
.modal-back{background:rgba(20,20,19,.45)}
.modal{border:1.5px solid #E2E0DA;border-radius:18px;box-shadow:0 18px 46px rgba(20,20,19,.14)}
.modal-head h3{font-family:Anton,Impact,'Arial Narrow Bold',sans-serif;font-weight:400;font-size:21px}
.folder-item{background:#FAFAF8;border:1px solid #E2E0DA}
.folder-item .btn{padding:7px 10px}
.ico.folder{background:#FFF6DC;color:#7A5600}
</style>
</head>
<body>
<div id="loginWrap" class="login-wrap hidden">
  <div class="login-card">
    <div class="big-logo">VS</div>
    <h1 id="loginTitle">Recovery Portal</h1>
    <p id="loginSub">Enter the Master Password to unlock the encrypted shadow vault.</p>
    <div class="field"><label for="pw1">Master Password</label><input type="password" id="pw1" autocomplete="current-password" placeholder="Master password"></div>
    <div class="field hidden" id="pw2Field"><label for="pw2">Confirm Password</label><input type="password" id="pw2" autocomplete="new-password" placeholder="Repeat master password"></div>
    <div class="err" id="loginErr"></div>
    <button class="btn primary" id="loginBtn" style="width:100%;padding:11px">Unlock Portal</button>
    <div class="note" id="loginNote" style="margin-top:12px">Access is only available for 127.0.0.1 after pressing Ctrl + Alt + S.</div>
  </div>
</div>

<div id="app" class="hidden">
  <div class="topbar">
    <div class="logo">VS</div>
    <div class="brand"><b>VexelShadowCore</b><small>Smart Shadow Vault · Local Recovery Portal</small></div>
    <div class="top-actions">
      <span class="chip green dot hide-sm">Local only · 127.0.0.1</span>
      <button class="btn sm ghost" id="refreshBtn">↻ Refresh</button>
      <button class="btn sm" id="lockBtn">Lock Portal</button>
    </div>
  </div>
  <div class="page">
    <div class="stats" id="stats"></div>
    <div class="savedbar" id="savedBar"></div>
    <div class="layout">
      <div class="side">
        <div class="panel">
          <h3>Shadow Sources</h3>
          <div id="sources"></div>
        </div>
        <div class="panel">
          <h3>Watched Folders (real-time versions)</h3>
          <div class="folder-add">
            <input type="text" id="folderPath" placeholder="C:\Users\Me\Documents">
            <button class="btn sm primary" id="addFolderBtn">Watch</button>
          </div>
          <div id="folders"></div>
        </div>
        <div class="panel">
          <h3>Recent Activity</h3>
          <div class="events" id="events"></div>
        </div>
      </div>
      <div class="main">
        <div class="panel" style="padding:14px 16px 16px">
          <div class="panel-head">
            <div>
              <h2 id="srcTitle">Select a shadow source</h2>
              <div class="sub" id="srcSub">Drives are silhouetted automatically &amp; silently when plugged in.</div>
            </div>
            <div id="srcBadges"></div>
          </div>
          <div class="restore-bar">
            <input type="text" id="restoreTarget" placeholder="Restore target folder (e.g. C:\VexelShadowRestore)">
            <button class="btn green" id="restoreBtn" disabled>⬇ 1-Click Restore Full Shadow</button>
          </div>
          <div class="note" id="restoreNote" style="margin-bottom:10px">Full Shadow files are decompressed byte-for-byte. Smart Proxy entries use the live source file when connected, otherwise they are skipped safely.</div>
          <div class="toolbar">
            <input type="search" id="search" placeholder="Search files in this source…">
            <div class="tabs" id="tabs">
              <button data-mode="all" class="on">All</button>
              <button data-mode="full">100% Full Shadow</button>
              <button data-mode="proxy">Smart Proxy</button>
              <button data-mode="pending">Pending</button>
            </div>
            <label class="note" style="display:flex;align-items:center;gap:5px"><input type="checkbox" id="showDeleted"> Show deleted</label>
            <button class="btn sm" id="loadFilesBtn">Reload Tree</button>
          </div>
          <div class="tree-wrap" id="treeWrap"><div class="empty">Choose a source on the left to inspect its full shadow tree.</div></div>
        </div>
      </div>
    </div>
  </div>
</div>

<div id="modalBack" class="modal-back hidden"><div class="modal" id="modal"></div></div>

<script>
const $=id=>document.getElementById(id);
let state={status:null, overview:null, sourceId:null, source:null, files:[], filter:'all', query:'', expanded:new Set(), needsSetup:false};
function esc(s){return String(s==null?'':s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));}
function fmtBytes(n){n=Number(n)||0;if(n<1024)return n+' B';const u=['KB','MB','GB','TB'];let i=-1;do{n/=1024;i++;}while(n>=1024&&i<u.length-1);return (n>=100?n.toFixed(0):n>=10?n.toFixed(1):n.toFixed(2))+' '+u[i];}
function fmtTime(ts){if(!ts)return '—';const d=new Date(Number(ts)*1000);if(isNaN(d))return '—';return d.toLocaleString();}
function extBadge(name){const p=String(name||'').split('.');if(p.length<2)return '•';return p.pop().slice(0,3).toUpperCase();}
async function api(path,opts){const r=await fetch(path,Object.assign({credentials:'same-origin'},opts||{}));let data=null;try{data=await r.json();}catch(e){}if(r.status===401 && path!=='/api/login' && path!=='/api/setup'){showLogin();throw new Error('locked');}if(!r.ok){throw new Error((data&&(data.error||data.message))||('HTTP '+r.status));}return data;}
function showLogin(){ $('app').classList.add('hidden'); $('loginWrap').classList.remove('hidden'); }
function showApp(){ $('loginWrap').classList.add('hidden'); $('app').classList.remove('hidden'); }
async function init(){
  try{
    const st=await (await fetch('/api/status',{cache:'no-store'})).json();
    state.status=st;
    if(st.needs_setup){ state.needsSetup=true; $('loginTitle').textContent='Create Master Password'; $('loginSub').textContent='First run: create the Master Password that unlocks this local Recovery Portal.'; $('pw2Field').classList.remove('hidden'); $('loginBtn').textContent='Create Password & Open Vault'; $('pw1').autocomplete='new-password'; }
    else { state.needsSetup=false; $('loginTitle').textContent='Recovery Portal'; $('loginSub').textContent='Enter the Master Password to unlock the encrypted shadow vault.'; $('pw2Field').classList.add('hidden'); $('loginBtn').textContent='Unlock Portal'; }
    showLogin();
    if(st.locked===false){ showApp(); await refreshAll(); }
    setTimeout(()=>{ try{$('pw1').focus();}catch(e){} },80);
  }catch(e){ showLogin(); $('loginErr').textContent='Portal unavailable.'; }
}
$('loginBtn').onclick=doLogin;
$('pw1').addEventListener('keydown',e=>{ if(e.key==='Enter'){ if(state.needsSetup&&$('pw2Field').classList.contains('hidden')===false) return; doLogin(); }});
$('pw2').addEventListener('keydown',e=>{ if(e.key==='Enter') doLogin(); });
async function doLogin(){
  const pw=$('pw1').value; $('loginErr').textContent='';
  if(!pw){ $('loginErr').textContent='Enter a password.'; return; }
  try{
    if(state.needsSetup){
      const pw2=$('pw2').value; if(pw.length<4){ $('loginErr').textContent='Use at least 4 characters.'; return; }
      if(pw!==pw2){ $('loginErr').textContent='Passwords do not match.'; return; }
      await api('/api/setup',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({password:pw})});
    } else {
      await api('/api/login',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({password:pw})});
    }
    $('pw1').value=''; $('pw2').value='';
    showApp(); await refreshAll();
  }catch(e){ $('loginErr').textContent=(e&&e.message&&e.message!=='locked')?e.message:'Could not unlock.'; }
}
$('lockBtn').onclick=async()=>{ try{ await api('/api/logout',{method:'POST',headers:{'Content-Type':'application/json'},body:'{}'}); }catch(e){} showLogin(); try{$('pw1').value='';}catch(e){} };
$('refreshBtn').onclick=()=>refreshAll();

async function refreshAll(){
  try{
    const ov=await api('/api/overview'); state.overview=ov;
    renderStats(ov.stats); renderSources(ov.sources); renderFolders(ov.watched_folders||ov.stats.watched_folders||[]); renderEvents(ov.events||[]);
    if(!state.sourceId && ov.sources && ov.sources.length){ selectSource(ov.sources[0].id); }
    else if(state.sourceId){ const s=ov.sources.find(x=>x.id===state.sourceId); if(s) state.source=s; renderSourceHeader(); }
  }catch(e){ if(e.message!=='locked') console.warn(e); }
}
function renderStats(st){
  const items=[
    ['Source Data',fmtBytes(st.logical_source_bytes),st.sources+' source(s)'],
    ['Smart Shadow Vault',fmtBytes(st.vault_bytes),st.unique_chunks.toLocaleString()+' unique chunks'],
    ['Saved',fmtBytes(st.saved_bytes),(st.saved_percent||0)+'% saved'],
    ['Full Shadowed',Number(st.full_files||0).toLocaleString(),fmtBytes(st.full_bytes)],
    ['Smart Proxies',Number(st.proxy_files||0).toLocaleString(),fmtBytes(st.proxy_bytes)],
    ['Versions',Number(st.versions||0).toLocaleString(),'snapshots kept']
  ];
  $('stats').innerHTML=items.map(x=>'<div class="stat"><div class="k">'+esc(x[0])+'</div><div class="v">'+esc(x[1])+'</div><div class="s">'+esc(x[2])+'</div></div>').join('');
  const total=Number(st.logical_source_bytes)||0, vault=Number(st.vault_bytes)||0;
  const pctSaved=Math.max(0,Math.min(100,Number(st.saved_percent)||0));
  $('savedBar').innerHTML='<div><div class="big">'+esc(fmtBytes(total))+' Source &nbsp;→&nbsp; '+esc(fmtBytes(vault))+' Smart Shadow Vault</div><div class="sub">Real-time Zstandard compression + FastCDC block deduplication · '+esc(fmtBytes(st.saved_bytes))+' saved ('+pctSaved+'%)</div></div>'+
    '<div class="progress" title="Vault vs Source"><i style="width:'+(total>0?Math.max(1,Math.min(100,(vault/Math.max(1,total))*100)):0)+'%"></i></div>';
}
function renderSources(list){
  const el=$('sources');
  if(!list||!list.length){ el.innerHTML='<div class="empty">No sources shadowed yet. Plug in a USB drive.</div>'; return; }
  el.innerHTML='';
  list.forEach(s=>{
    const d=document.createElement('div'); d.className='src'+(s.id===state.sourceId?' on':'');
    const conn=s.connected?'<span class="chip green dot hide-sm">Connected</span>':'<span class="chip gray dot hide-sm">Offline</span>';
    d.innerHTML='<div class="name">'+(s.type==='drive'?'💾 ':'📁 ')+esc(s.label||s.id)+'</div><div class="path">'+esc(s.root_path||'')+'</div>'+
      '<div class="meta"><span class="chip green">Full '+Number(s.full_files||0).toLocaleString()+'</span><span class="chip amber">Proxy '+Number(s.proxy_files||0).toLocaleString()+'</span>'+
      (Number(s.pending_files||0)>0?'<span class="chip blue">Pending '+Number(s.pending_files||0)+'</span>':'')+'<span class="chip">'+esc(fmtBytes(s.total_bytes))+'</span>'+conn+'</div>';
    d.onclick=()=>selectSource(s.id);
    el.appendChild(d);
  });
}
function renderFolders(list){
  const el=$('folders');
  if(!list||!list.length){ el.innerHTML='<div class="note">No watched folders yet. Added folders are snapshotted on every create/edit with deduplicated Zstd blocks.</div>'; return; }
  el.innerHTML='';
  list.forEach(p=>{
    const d=document.createElement('div'); d.className='folder-item';
    d.innerHTML='<span class="mono">'+esc(p)+'</span>';
    const b=document.createElement('button'); b.className='pill-btn'; b.textContent='Remove';
    b.onclick=async()=>{ try{ await api('/api/folders/remove',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({path:p})}); await refreshAll(); }catch(e){} };
    d.appendChild(b); el.appendChild(d);
  });
}
function renderEvents(ev){
  const el=$('events');
  if(!ev||!ev.length){ el.innerHTML='<div class="note">No activity yet.</div>'; return; }
  el.innerHTML=ev.slice(0,40).map(e=>'<div><b>'+esc(e.kind)+'</b> <span class="muted">'+esc(fmtTime(e.ts))+'</span><br>'+esc(e.detail)+'</div>').join('');
}
async function selectSource(id){
  state.sourceId=id; state.expanded=new Set(); state.query=''; $('search').value='';
  const s=(state.overview&&state.overview.sources||[]).find(x=>x.id===id); state.source=s||null;
  renderSources(state.overview?state.overview.sources:[]); renderSourceHeader();
  const def='C:\\VexelShadowRestore\\'+String((s&&s.label)||'shadow').replace(/[^\w.-]+/g,'_');
  $('restoreTarget').value=def;
  await loadFiles();
}
function renderSourceHeader(){
  const s=state.source;
  $('restoreBtn').disabled=!s;
  if(!s){ $('srcTitle').textContent='Select a shadow source'; $('srcSub').textContent=''; $('srcBadges').innerHTML=''; return; }
  $('srcTitle').textContent=s.label||s.id;
  $('srcSub').textContent=(s.root_path||'')+' · blueprint '+Number(s.total_files||0).toLocaleString()+' files · '+fmtBytes(s.total_bytes)+(s.scan_seconds?' · scanned in '+Number(s.scan_seconds).toFixed(2)+'s':'');
  $('srcBadges').innerHTML='<span class="chip green">Full '+Number(s.full_files||0).toLocaleString()+'</span> <span class="chip amber">Proxy '+Number(s.proxy_files||0).toLocaleString()+'</span> <span class="chip '+(s.connected?'green':'gray')+'">'+esc(s.status||'')+'</span>';
}
async function loadFiles(){
  if(!state.sourceId){ return; }
  $('treeWrap').innerHTML='<div class="empty">Loading shadow tree…</div>';
  try{
    const data=await api('/api/source/'+encodeURIComponent(state.sourceId)+'/files?include_deleted='+($('showDeleted').checked?'1':'0'));
    state.files=data.items||[];
    renderTree();
  }catch(e){ $('treeWrap').innerHTML='<div class="empty">Could not load files: '+esc(e.message)+'</div>'; }
}
function matchesQuery(it){
  const q=state.query.trim().toLowerCase(); if(q && String(it.rel_path||'').toLowerCase().indexOf(q)<0) return false;
  const f=state.filter;
  if(f==='full') return !it.is_dir && it.shadow_mode==='full';
  if(f==='proxy') return !it.is_dir && it.shadow_mode==='proxy';
  if(f==='pending') return !it.is_dir && it.shadow_mode!=='full' && it.shadow_mode!=='proxy';
  return true;
}
function buildTree(items){
  const root={name:'',path:'',children:new Map(),item:null,isDir:true};
  items.forEach(it=>{
    const parts=String(it.rel_path||'').split('/').filter(Boolean);
    let node=root;
    let acc='';
    for(let i=0;i<parts.length;i++){
      const p=parts[i]; acc=acc?acc+'/'+p:p;
      let ch=node.children.get(p);
      const last=i===parts.length-1;
      if(!ch){ ch={name:p,path:acc,children:new Map(),item:last?it:null,isDir:last?!!it.is_dir:true}; node.children.set(p,ch); }
      else if(last && it.is_dir){ ch.isDir=true; ch.item=it; }
      node=ch;
    }
  });
  const sortRec=n=>{ n.children=new Map([...n.children.entries()].sort((a,b)=>{const A=a[1],B=b[1]; if(A.isDir!==B.isDir) return A.isDir?-1:1; return a[0].localeCompare(b[0],undefined,{numeric:true,sensitivity:'base'});})); n.children.forEach(sortRec); };
  sortRec(root); return root;
}
function fileRowHtml(it,depth,trailing){
  const isDir=!!it.is_dir; const cls=isDir?'folder':(it.shadow_mode==='full'?'full':(it.shadow_mode==='proxy'?'proxy':''));
  const ico=isDir?'📁':extBadge(it.name);
  const badge=isDir?'':(it.shadow_mode==='full'?'<span class="chip green dot">100% Full Shadow</span>':(it.shadow_mode==='proxy'?'<span class="chip amber dot">Smart Proxy</span>':'<span class="chip blue dot">Pending</span>'));
  const del=it.deleted?' <span class="chip red">Deleted</span>':'';
  const actions=isDir?'':(
    (it.shadow_mode==='full'?'<a class="pill-btn green" href="/api/file/'+it.id+'/download">Download</a>':'')+
    (it.shadow_mode==='proxy'?'<button class="pill-btn amber" onclick="openProxy('+it.id+')">Preview</button>':'')+
    (Number(it.versions_count||0)>1||isDir===false&&it.versions_count?'<button class="pill-btn" onclick="openVersions('+it.id+')">v'+Number(it.versions_count||0)+'</button>':'')
  );
  return '<td><div class="name-cell" style="padding-left:'+(depth*16)+'px">'+trailing+'<span class="ico '+cls+'">'+esc(ico)+'</span><span class="nm" title="'+esc(it.rel_path)+'">'+esc(it.name)+'</span>'+del+'</div></td>'+
    '<td class="size">'+(isDir?'':esc(fmtBytes(it.size)))+'</td><td class="muted hide-sm">'+(isDir?'':esc(fmtTime((it.mtime_ns||0)/1e9)))+'</td><td>'+badge+'</td><td><div class="row-actions">'+actions+'</div></td>';
}
function renderTree(){
  const wrap=$('treeWrap');
  const items=state.files||[];
  const searching=!!(state.query.trim()) || state.filter!=='all';
  const head='<table class="tree"><thead><tr><th>Name / Full Shadow Tree</th><th style="width:92px">Size</th><th class="hide-sm" style="width:150px">Modified</th><th style="width:150px">Shadow Status</th><th style="width:210px"></th></tr></thead><tbody>';
  if(searching){
    const list=items.filter(it=>!it.is_dir && matchesQuery(it));
    if(!list.length){ wrap.innerHTML='<div class="empty">No files match the current filter.</div>'; return; }
    const shown=list.slice(0,800);
    wrap.innerHTML=head+shown.map(it=>'<tr>'+fileRowHtml(it,0,'')+'</tr>').join('')+'</tbody></table>'+((list.length>shown.length)?'<div class="empty">Showing first '+shown.length+' of '+list.length+' matches — refine search to narrow.</div>':'');
    return;
  }
  if(!items.length){ wrap.innerHTML='<div class="empty">This source has no blueprint entries yet.</div>'; return; }
  const root=buildTree(items);
  const rows=[];
  function walk(node,depth){
    node.children.forEach(ch=>{
      if(ch.isDir){
        const it=ch.item||{name:ch.name,rel_path:ch.path,is_dir:true,shadow_mode:'dir'};
        const exp=state.expanded.has(ch.path);
        const twist='<button class="twisty" data-path="'+esc(ch.path)+'">'+(exp?'▾':'▸')+'</button>';
        rows.push('<tr class="folder-row" data-folder="'+esc(ch.path)+'">'+fileRowHtml(it,depth,twist)+'</tr>');
        if(exp) walk(ch,depth+1);
      } else if(ch.item){
        rows.push('<tr>'+fileRowHtml(ch.item,depth,'<span style="width:18px;display:inline-block"></span>')+'</tr>');
      }
    });
  }
  walk(root,0);
  wrap.innerHTML=head+rows.join('')+'</tbody></table>';
  wrap.querySelectorAll('.twisty').forEach(b=>{ b.onclick=e=>{ e.stopPropagation(); const p=b.dataset.path; if(state.expanded.has(p)) state.expanded.delete(p); else state.expanded.add(p); renderTree(); }; });
}
// toolbar events
$('tabs').addEventListener('click',e=>{ const b=e.target.closest('button[data-mode]'); if(!b)return; state.filter=b.dataset.mode; [...$('tabs').children].forEach(x=>x.classList.toggle('on',x===b)); renderTree(); });
let searchTimer=0; $('search').addEventListener('input',()=>{ clearTimeout(searchTimer); searchTimer=setTimeout(()=>{ state.query=$('search').value; renderTree(); },160); });
$('showDeleted').addEventListener('change',loadFiles);
$('loadFilesBtn').onclick=loadFiles;
$('restoreBtn').onclick=async()=>{
  if(!state.sourceId) return;
  const target=$('restoreTarget').value.trim(); if(!target){ alert('Enter a restore target folder.'); return; }
  const btn=$('restoreBtn'); btn.disabled=true; btn.textContent='Restoring…';
  try{
    const r=await api('/api/restore',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({source_id:state.sourceId,target_dir:target})});
    let msg='Restored '+r.restored+' full-shadow files ('+fmtBytes(r.restored_bytes)+') to '+r.target_dir;
    if(r.restored_proxy_live) msg+=' · '+r.restored_proxy_live+' proxy files copied from live source';
    if(r.skipped_proxy) msg+=' · '+r.skipped_proxy+' proxy entries skipped (source offline / not fully streamed)';
    if(r.failed) msg+=' · '+r.failed+' failed';
    $('restoreNote').textContent=msg;
  }catch(e){ $('restoreNote').textContent='Restore failed: '+e.message; }
  btn.disabled=false; btn.textContent='⬇ 1-Click Restore Full Shadow';
  refreshAll();
};
$('addFolderBtn').onclick=async()=>{
  const p=$('folderPath').value.trim(); if(!p) return;
  try{ await api('/api/folders/add',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({path:p})}); $('folderPath').value=''; await refreshAll(); }
  catch(e){ $('restoreNote').textContent='Could not watch folder: '+e.message; }
};
function closeModal(){ $('modalBack').classList.add('hidden'); $('modal').innerHTML=''; }
$('modalBack').addEventListener('click',e=>{ if(e.target===$('modalBack')) closeModal(); });
function showModal(html){ $('modal').innerHTML='<div class="modal-head"><h3>Details</h3><button class="btn sm" onclick="closeModal()">Close</button></div>'+html; $('modalBack').classList.remove('hidden'); }
async function openProxy(id){
  try{
    const p=await api('/api/file/'+id+'/proxy');
    let html='';
    if(p.thumbnail) html+='<img class="thumb" src="'+p.thumbnail+'" alt="preview">';
    html+='<div class="kv">'+
      '<b>File</b><span>'+esc(p.name||'')+'</span>'+
      '<b>Path</b><span class="mono">'+esc(p.rel_path||'')+'</span>'+
      '<b>Size</b><span>'+esc(fmtBytes(p.size))+'</span>'+
      '<b>Mode</b><span><span class="chip amber dot">Smart Proxy</span></span>'+
      '<b>Classification</b><span>'+esc(p.classification||'')+'</span>'+
      '<b>Preview</b><span>'+esc(p.preview_kind||'metadata')+'</span>'+
      '<b>Header bytes</b><span>'+(p.header_len?esc(fmtBytes(p.header_len)):'—')+'</span>'+
      '<b>Partial xxhash</b><span class="mono">'+esc(p.partial_hash||p.quick_hash||'—')+'</span>'+
      '<b>Quick fingerprint</b><span class="mono">'+esc(p.quick_hash||'—')+'</span>'+
      '<b>Note</b><span>'+esc(p.note||'')+'</span></div>';
    showModal(html);
  }catch(e){ showModal('<div class="err">'+esc(e.message)+'</div>'); }
}
async function openVersions(id){
  try{
    const r=await api('/api/file/'+id+'/versions');
    const rows=(r.versions||[]).map(v=>'<div class="ver-row"><span class="chip '+(v.mode==='full'?'green':'amber')+'">'+(v.mode==='full'?'100% Full Shadow':'Smart Proxy')+'</span><b>v'+esc(v.version_no)+'</b><span class="muted">'+esc(fmtTime(v.created_at))+'</span><span>'+esc(fmtBytes(v.size))+'</span><span class="muted">'+esc(v.reason||'')+'</span><span style="margin-left:auto">'+(v.mode==='full'?'<a class="pill-btn green" href="/api/version/'+v.id+'/download">Download</a>':'')+'</span></div>').join('');
    showModal('<div class="note" style="margin-bottom:8px">'+esc(r.rel_path||'')+' · '+ (r.versions||[]).length +' version(s)</div>'+ (rows||'<div class="empty">No versions.</div>'));
  }catch(e){ showModal('<div class="err">'+esc(e.message)+'</div>'); }
}
window.openProxy=openProxy; window.openVersions=openVersions; window.closeModal=closeModal;
init();
</script>
</body>
</html>
"""
