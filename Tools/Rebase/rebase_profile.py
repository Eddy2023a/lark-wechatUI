import json
import pathlib
import struct
import tempfile

import sys
import subprocess

here = pathlib.Path(__file__).resolve().parent
archive = pathlib.Path(sys.argv[1])
asset_dir = pathlib.Path(sys.argv[2])
node = sys.argv[3]
raw = archive.read_bytes()
_, header_size, _, json_size = struct.unpack_from('<4I', raw)
header = json.loads(raw[16:16 + json_size])
data = raw[8 + header_size:]
if b'local-group-avatar-mosaic' in raw:
    raise SystemExit("输入应为未打补丁的原始资源")

def read(entry):
    start = int(entry['offset'])
    return data[start:start+entry['size']].decode()

paths = {}
def locate(name, suffix, *markers, family=""):
    matches = []
    for directory, block in header["files"].items():
        if not directory.startswith(family):
            continue
        for filename, entry in block.get("files", {}).items():
            if not filename.endswith(suffix) or "offset" not in entry:
                continue
            offset = int(entry["offset"])
            content = data[offset:offset+entry["size"]]
            if all(marker.encode() in content for marker in markers):
                matches.append((f"{directory}/{filename}", entry))
    if len(matches) != 1:
        raise SystemExit(f"{name} 应唯一匹配，目前找到 {len(matches)} 个，未修改飞书")
    paths[name], entry = matches[0]
    return entry

js = locate("feed", ".js", "452853(e,t,n){", "48044(e,t,n){", "customAvatar:f", family="messenger")
css = locate("list", ".css", ".a6cd1b7d .avatarWithBadge{width:36px;height:36px}", family="messenger")
header_css = locate("chat", ".css", ".avatar{background-size:cover", ".avatar img{border-radius:inherit", family="messenger-chat")
header_current = locate("header", ".js", "603999(e,t,s){", "renderAvatarByChatType()", family="common")
header_legacy = locate("headerLegacy", ".js", "840179(e,t,s){", "548551(e,t,s){", "group_avatar_pc", family="common")

def own_styles(name):
    return (here / f"avatar-{name}.css").read_text()

base_css = read(css) + own_styles("list")
base_header_css = read(header_css) + own_styles("chat")

import re
implementation = (here / 'feishu-group-mosaic.js').read_text()
bundle = read(js)

def insert_feed(module_id, custom, extent):
    global bundle
    start = bundle.index(f"{module_id}(e,t,n){{")
    tail = bundle[start:]
    following = re.search(r"\},\d+\(\w+,\w+,\w+\)\{", tail)
    assert following
    end = start + following.start()
    module = bundle[start:end]
    renderer = re.search(r"\b(\w+)=n\(476207\)", module)[1]
    react = re.search(r"\b(\w+)=n\(135896\)", module)[1]
    anchor = re.search(r"let \w+=\(0,\w+\.(?:memo|A)\)", module)[0]
    body = implementation.replace('const R = o;',f'const R = {react};').replace('const jsx = a.jsx;',f'const jsx = {renderer}.jsx;').replace('s.cCf.USER','localAvatarEnums.cCf.USER')
    preamble = 'const localAvatarEnums=n(125172);const requireChatApi=()=>n(502453).default;const requireChatterAvatar=()=>n(852428).Ay;\n'
    module = module.replace(anchor,preamble+body+'\n'+anchor,1)
    key = "miniAvatarKey" if extent == 44 else "isThread"
    anchor = re.search(rf"return\(0,{renderer}\.jsx\)\(\w+(?:\.A)?,\{{{key}:",module)[0]
    drawing = f'const mosaic=useGroupMosaic(!{custom}&&!e.isCrypto&&e.type===localAvatarEnums.U4w.CHAT&&e.chatType===localAvatarEnums.t5A.GROUP?String(e.chatId||e.id||""):"",{extent});'
    module = module.replace(anchor,drawing+anchor,1)
    anchor = f'customAvatar:{custom}}})'
    assert module.count(anchor) == 1
    module = module.replace(anchor,('customAvatar:'+custom+'||mosaic})'))
    bundle = bundle[:start] + module + bundle[end:]

insert_feed("452853","f",44)
insert_feed("48044","t",36)

style = base_css + """
.local-group-avatar-mosaic{display:flex;flex-direction:column;justify-content:center;align-items:center;gap:1px;width:var(--local-group-extent);height:var(--local-group-extent);flex:none;box-sizing:border-box;border-radius:8px;background:var(--fill-neutral-2,#e9eaed);overflow:hidden}
.local-group-avatar-row{display:flex;justify-content:center;gap:1px}
.local-group-avatar-tile{display:block;position:relative;width:var(--local-group-tile);height:var(--local-group-tile);overflow:hidden;contain:paint;clip-path:inset(0);flex:none;border-radius:0}
.local-group-avatar-mosaic .local-group-avatar-tile :is(span,div,svg){box-sizing:border-box;width:100%!important;height:100%!important;min-width:0!important;min-height:0!important;margin:0!important;border-radius:0!important;transform:none!important;display:block!important}
.local-group-avatar-mosaic .local-group-avatar-tile img{width:100%!important;height:100%!important;border-radius:0!important;object-fit:cover;display:block!important;margin:0!important;position:absolute!important;inset:0}
.local-group-avatar-probe{position:absolute;width:24px;height:24px;opacity:0;pointer-events:none;overflow:hidden}
"""
header_edits = []
header_style = base_header_css + style[style.index(".local-group-avatar-mosaic{"):] + """
.local-group-avatar-header{display:inline-flex;vertical-align:middle}
"""
header_edits.append((header_css,header_style))
for filename, variants in {
    'header': [('603999','l','_','this.handleAvatarClick')],
    'headerLegacy': [
        ('840179','A','M','e=>this.handleHeaderClick({e,trackAction:"group_avatar_pc"})'),
        ('548551','C','k','e=>this.handleHeaderClick({e,trackAction:"group_avatar_pc"})')
    ]
}.items():
    entry = {'header':header_current,'headerLegacy':header_legacy}[filename]
    source = read(entry)
    for number,renderer,avatar,activate in variants:
        signature = number+'(e,t,s){'
        index = source.index(signature) + len(signature)
        code = implementation.replace('const R = o;', 'const R = s(135896);').replace('const jsx = a.jsx;', 'const jsx = s(476207).jsx;').replace('person.type === s.cCf.USER','person.type === s(125172).cCf.USER')
        code += """
function LocalChatGroupAvatar({chatId, onClick, fallback}) {
  const mosaic = useGroupMosaic(chatId, 36);
  return mosaic ? jsx("span", {
    className:"local-group-avatar-header lark-drag-disable",
    onClick,
    children:mosaic
  }) : fallback;
}
"""
        preamble = 'const requireChatApi=()=>s(502453).default;const requireChatterAvatar=()=>s(852428).Ay;\n'
        rule = r'\(0,(\w+)\.jsx\)\((\w+)\.Ay,\{size:"middle",className:"lark-drag-disable",chatId:e.id,avatarKey:t,onClick:(this.handleAvatarClick|e=>this.handleHeaderClick\(\{e,trackAction:"group_avatar_pc"\}\))\}\)'
        match = re.search(rule, source[index:])
        assert match, f"未找到群聊头像组件 {number}"
        original = match[0]
        renderer, _, activate = match.groups()
        replacement = '(0,'+renderer+'.jsx)(LocalChatGroupAvatar,{chatId:e.isCrypto?"":String(e.id),onClick:'+activate+',fallback:'+original+'})'
        source = source[:index]+"const LocalChatGroupAvatar=(()=>{\n"+preamble+code+"\nreturn LocalChatGroupAvatar;})();\n"+source[index:].replace(original,replacement,1)
    header_edits.append((entry,source))

with tempfile.TemporaryDirectory() as temp:
    for index, code in enumerate([bundle, *(content for _, content in header_edits[1:])]):
        check = pathlib.Path(temp) / f"chunk-{index}.mjs"
        check.write_text(code)
        subprocess.run([node, "--check", str(check)], check=True)

asset_dir.mkdir(exist_ok=False, parents=True)
(asset_dir / "assets.json").write_text(json.dumps(paths))
entries = dict(list=css,chat=header_css,feed=js,header=header_current,headerLegacy=header_legacy)
full = dict(list=style,chat=header_style,feed=bundle, header=header_edits[1][1],headerLegacy=header_edits[2][1])
for name, entry in entries.items():
    original = read(entry)
    shape = {"list":base_css,"chat":base_header_css}.get(name,original)
    for variant, text in [("original",original),("shape",shape),("full",full[name])]:
        (asset_dir / f"{variant}-{name}.asset").write_bytes(text.encode())
