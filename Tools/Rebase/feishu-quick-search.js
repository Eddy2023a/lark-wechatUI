const LocalQuickSearch = (() => {
  const React = a;
  const jsx = r.jsx;
  const userLimit = 6;
  const groupLimit = 8;
  const cache = new Map();
  let sequence = 0;

  function cached(key, fetch) {
    const found = cache.get(key);
    if (found && Date.now() < found.until) {
      cache.delete(key);
      cache.set(key,found);
      return found.promise;
    }
    const promise = fetch().catch(error => {
      if (cache.get(key)?.promise === promise) cache.delete(key);
      throw error;
    });
    if (cache.size >= 80) cache.delete(cache.keys().next().value);
    cache.set(key,{promise,until:Date.now()+60000});
    return promise;
  }
  const styles = `
  .local-quick-search{position:relative}
  .local-quick-search::before{content:"";position:absolute;top:8px;left:9px;width:8px;height:8px;border:1.4px solid var(--icon-n3,#7b8290);border-radius:50%;pointer-events:none}
  .local-quick-search::after{content:"";position:absolute;top:17px;left:18px;width:5px;height:1.4px;transform:rotate(45deg);background:var(--icon-n3,#7b8290);pointer-events:none}
  .local-quick-search{min-width:86px;flex:0 1 154px;max-width:235px;margin:0 10px 0 auto}
  .local-quick-search input{box-sizing:border-box;width:100%;height:30px;padding:0 9px 0 27px;border:1px solid var(--line-border-component,#d6d8db);border-radius:8px;font:inherit;font-size:12px;background:var(--bg-body,#fff);color:var(--text-title,#1f2329)}
  .local-quick-search input:focus{outline:2px solid var(--primary-pri-500,#3370ff);outline-offset:-1px}
  .local-quick-panel{position:fixed;z-index:2147483600;display:flex;flex-direction:column;max-height:var(--quick-space);overflow:hidden;border:1px solid var(--line-border-component,#dddfe3);border-radius:10px;background:var(--bg-body,#fff);color:var(--text-title,#1f2329);box-shadow:0 6px 24px rgba(0,0,0,.15);font-size:13px}
  .local-quick-results{overflow-y:auto;overscroll-behavior-y:contain;scrollbar-gutter:stable;min-height:0;padding:5px 7px}
  .local-quick-avatar{position:relative;flex:none;width:32px;height:32px;overflow:hidden;border-radius:8px;background:var(--fill-tag,#e8efff);color:var(--primary-content-default,#3265cf);display:grid;place-items:center;font-size:11px;font-weight:650}
  .local-quick-avatar>:is(div,span):not(.local-group-avatar-mosaic),.local-quick-avatar>:is(div,span):not(.local-group-avatar-mosaic) :is(.avatar,.ud__avatar,.larkc-avatar,.larkw-avatar){border-radius:8px!important;overflow:hidden}
  .local-quick-avatar:not(:has(.local-group-avatar-mosaic)) img{position:absolute;inset:0;width:100%;height:100%;object-fit:cover;border-radius:8px!important}
  .local-quick-avatar>div,.local-quick-avatar>span{width:32px!important;height:32px!important}
  .local-quick-copy{min-width:0;flex:1}
  .local-quick-title{font-weight:400}
  .local-quick-mark{color:var(--primary-content-default,#285ccc);background:none;font-weight:inherit}
  .local-quick-label:not(:first-child){margin-top:4px;border-top:1px solid var(--line-divider-default,rgba(120,130,145,.18))}
  .local-quick-label{padding:8px 8px 4px;font-weight:600;color:var(--text-caption,#646a73);font-size:11px}
  .local-quick-row{display:flex;align-items:center;gap:9px;width:100%;text-align:left;cursor:pointer;background:none;border:0;color:inherit;font:inherit;padding:7px 8px;border-radius:6px}
  .local-quick-row:hover,.local-quick-row:focus-visible,.local-quick-row[data-active="true"]{background:var(--fill-hover,#eff0f1)}
  .local-quick-title,.local-quick-sub{display:block;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
  .local-quick-sub,.local-quick-empty{color:var(--text-caption,#646a73);font-size:11px}
  .local-quick-empty{padding:6px 8px 9px}
  .local-quick-global{border-top:1px solid var(--line-border-component,#eee);border-radius:0;padding:9px 13px;color:var(--primary-content-default,#245bdb)}
  `;

  let mosaicDB;
  function readMosaic(id) {
    if (!mosaicDB) mosaicDB = new Promise((resolve, reject) => {
      const request = indexedDB.open("local-feishu-group-avatars", 1);
      request.onsuccess = () => resolve(request.result);
      request.onerror = () => reject(request.error);
    });
    return mosaicDB.then(db => new Promise(resolve => {
      if (!db.objectStoreNames.contains("mosaics")) return resolve([]);
      const request = db.transaction("mosaics").objectStore("mosaics").get(id);
      request.onsuccess = () => resolve(request.result?.members?.slice(0,9) || []);
      request.onerror = () => resolve([]);
    })).catch(() => []);
  }

  function ResultAvatar({item,title}) {
    const group = item.kind === "GROUP_CHAT";
    const id = group ? item.id : item.message?.chatId;
    const [snapshot,setSnapshot] = React.useState(null);
    React.useEffect(() => {
      if (!id) return;
      let active = true;
      readMosaic(String(id)).then(members => {if(active)setSnapshot({id,members});});
      return () => {active = false;};
    },[id]);
    const members = snapshot && snapshot.id === id ? snapshot.members : null;
    let content;
    if (members?.length) {
      const layouts = [[],[1],[2],[1,2],[2,2],[2,3],[3,3],[1,3,3],[2,3,3],[3,3,3]];
      const size = members.length > 4 ? 8 : 12;
      const MemberAvatar = n(852428).Ay;
      let start = 0;
      content = jsx("span",{className:"local-group-avatar-mosaic",style:{"--local-group-extent":"32px"},
        children:layouts[members.length].map((count,index)=>jsx("span",{className:"local-group-avatar-row",
          children:members.slice(start,start+=count).map(person=>jsx("span",{className:"local-group-avatar-tile",
            style:{"--local-group-tile":size+"px"},children:jsx(MemberAvatar,{chatterId:person.id,avatarKey:person.key,size,disablePreload:true})},person.id))},index))});
    } else if (item.avatarKey) {
      content = jsx(n(606140).A,{avatarKey:item.avatarKey,size:32,disablePreload:true});
    } else {
      content = title.slice(0,2);
    }
    return jsx("span",{className:"local-quick-avatar","aria-hidden":true,children:content});
  }

  function label(text) {
    return String(text || "").replace(/<\/?(?:em|b|h|strong|highlight)(?:\s[^>]*)?>/gi, "");
  }

  async function search(query, kind, memberId) {
    const types = n(868828);
    const type = types.GF[kind];
    const item = kind === "GROUP_CHAT"
      ? {type, entityFilter:{groupChatFilter:{...(memberId ? {chatMemberIds:[memberId]} : {}),searchTypes:[],searchShield:true,needFrozenChat:true}}}
      : kind === "MESSAGE" ? {type,entityFilter:{messageFilter:{}}} : {type,entitySelector:{userSelector:{relationTag:true}}};
    const seq = ++sequence;
    const result = await n(729396).px(n(601686).XsU, {header:{
      query, sessionSeqId:seq, searchSession:`LARKW_MENTION_SEARCH-LOCAL-${seq}`,
      searchContext:{entityItems:[item],commonFilter:{includeOuterTenant:false,useExtendedSearchV2:true},
        ...(kind === "GROUP_CHAT" ? {tagName:"SEARCH_CHATS_IN_ADVANCE_SCENE",requestSource:types.CR.COMBINE_SERVER_AND_HOLD} : kind === "MESSAGE" ? {tagName:"SEARCH_MESSAGES",requestSource:types.CR.COMBINE_SERVER_AND_HOLD} : {})},
      isForce:true, titleLayout:{width:200},summaryLayout:{width:202},queryLen:query.length,
      locale:"zh_CN", extraParams:{explanationTagEnable:true}
    }});
    return (result?.results || []).filter(entry => entry.type === type && entry.id)
      .map(entry => ({
        id:String(entry.id), title:label(entry.titleHighlighted || entry.title),
        detail:label(entry.summaryHighlighted || entry.summary),
        avatarKey:entry.avatarKey, kind,
        chatId:entry.resultMeta?.userMeta?.p2pChatInfo?.chatId,
        message:entry.resultMeta?.messageMeta
      })).filter(entry => entry.title || entry.detail);
  }

  async function openContact(person) {
    let id = person.chatId;
    if (!id || id === "0") {
      const result = await n(502453).default.createP2PChat([person.id]);
      id = result?.chatId || Object.values(result?.entity?.chats || {})[0]?.id;
    }
    if (!id) throw Error("飞书未返回私聊会话");
    return openChat(id);
  }

  function openChat(id, message) {
    return n(78294).to("messenger/feed", {...(message ? {position:message.position,threadId:message.threadId,threadPosition:message.threadPosition,threadChatPosition:message.threadChatPosition,showBlink:true} : {}),id, feedEntityType:n(125172).U4w.CHAT, shouldPeakFeed:true, sourceType:"search"});
  }

  function openGlobal(query) {
    return n(661576).yK({query,type:"top",initFocus:true});
  }

  return function QuickSearch() {
    const [value, setValue] = React.useState("");
    const [open, setOpen] = React.useState(false);
    const [composing, setComposing] = React.useState(false);
    const [people, setPeople] = React.useState([]);
    const [namedGroups, setNamedGroups] = React.useState([]);
    const [namedGroupsPending, setNamedGroupsPending] = React.useState(false);
    const [groups, setGroups] = React.useState([]);
    const [showAllGroups, setShowAllGroups] = React.useState(false);
    const [messages, setMessages] = React.useState([]);
    const [messagePending, setMessagePending] = React.useState(false);
    const [pending, setPending] = React.useState(false);
    const [issue, setIssue] = React.useState("");
    const [rect, setRect] = React.useState(null);
    const field = React.useRef(null);
    const panel = React.useRef(null);
    const [activeRow, setActiveRow] = React.useState("");
    const resultId = "local-quick-search-results";
    const query = value.trim();
    React.useEffect(() => {
      if (!open || !query || composing) return;
      let live = true;
      setPending(true);
      setMessagePending(true);
      setNamedGroupsPending(true);
      setIssue("");
      const timers = [];
      function schedule(key, delay, request) {
        if ((cache.get(key)?.until || 0) > Date.now()) request();
        else timers.push(setTimeout(request,delay));
      }
      schedule("user:"+query,45,async () => {
        try {
          const people = (await cached("user:"+query,()=>search(query,"USER"))).slice(0,userLimit);
          if (!live) return;
          setPeople(people);
          const exact = people.find(person => person.title.toLowerCase() === query.toLowerCase());
          const person = exact || (people.length === 1 ? people[0] : null);
          if (person) {
            const groups = await cached("member-groups:"+person.id,()=>search("","GROUP_CHAT",person.id));
            if (!live) return;
            const matches = groups.length ? groups
              : await cached("member-groups:"+person.id+":"+query,()=>search(query,"GROUP_CHAT",person.id));
            if (live) setGroups(matches.slice(0,groupLimit).map(group=>({...group,person:person.title})));
          }
        } catch {
          if (live) setIssue("快捷查询未完成，可试试全局搜索。");
        } finally {
          if (live) setPending(false);
        }
      });
      schedule("group-name:"+query,85,() => {
        cached("group-name:"+query,()=>search(query,"GROUP_CHAT"))
          .then(items=>{if(live)setNamedGroups(items.slice(0,groupLimit));})
          .catch(()=>{if(live)setIssue("部分结果未加载，可试试全局搜索。");})
          .finally(()=>{if(live)setNamedGroupsPending(false);});
      });
      schedule("message:"+query,150,() => {
        cached("message:"+query,()=>search(query,"MESSAGE"))
          .then(items=>{if(live)setMessages(items);})
          .catch(()=>{if(live)setIssue("部分结果未加载，可试试全局搜索。");})
          .finally(()=>{if(live)setMessagePending(false);});
      });
      return () => {live = false; timers.forEach(clearTimeout);};
    }, [open,query,composing]);

    const close = React.useCallback(() => {
      setOpen(false);
      setValue("");
      setActiveRow("");
      setComposing(false);
      setPeople([]);
      setNamedGroups([]);
      setNamedGroupsPending(false);
      setGroups([]);
      setShowAllGroups(false);
      setMessages([]);
      setPending(false);
      setMessagePending(false);
      setIssue("");
    }, []);

    React.useEffect(() => {
      if (!open) return;
      function closeOutside(event) {
        if (!field.current?.contains(event.target) && !panel.current?.contains(event.target)) close();
      }
      window.addEventListener("pointerdown",closeOutside,true);
      window.addEventListener("blur",close);
      return () => {
        window.removeEventListener("pointerdown",closeOutside,true);
        window.removeEventListener("blur",close);
      };
    }, [open,close]);

    function show() {
      if (!field.current) return;
      const bounds = field.current.getBoundingClientRect();
      const width = Math.min(320, window.innerWidth - 16);
      setRect({left:Math.max(8,Math.min(bounds.left,window.innerWidth-width-8)),top:bounds.bottom+5,width,
        "--quick-space":Math.max(100,Math.min(430,window.innerHeight-bounds.bottom-13))+"px"});
      setOpen(true);
    }

    async function perform(action) {
      try { await action(); close(); }
      catch { setIssue("飞书没有打开目标，可试试全局搜索。"); }
    }

    function navigate(event) {
      if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return;
      const rows = Array.from(panel.current?.querySelectorAll("button") || []);
      if (!rows.length) return;
      event.preventDefault();
      event.stopPropagation();
      const index = rows.findIndex(row => row.id === activeRow);
      const next = event.key === "ArrowDown" ? rows[index + 1] : rows[index < 0 ? rows.length - 1 : index - 1];
      if (!next) return;
      setActiveRow(next.id);
      next.scrollIntoView({block:"nearest"});
    }

    function highlight(text) {
      const index = text.toLowerCase().indexOf(query.toLowerCase());
      if (!query || index < 0) return text;
      return [text.slice(0,index),jsx("mark",{className:"local-quick-mark",children:text.slice(index,index+query.length)}),text.slice(index+query.length)];
    }

    function row(item, detail, action) {
      const title = item.title || "聊天消息";
      const id = resultId + "-" + item.kind + "-" + item.id;
      return jsx("button",{id,"data-active":id === activeRow,type:"button",className:"local-quick-row",onClick:() => perform(action),
        children:[jsx(ResultAvatar,{item,title}),
          jsx("span",{className:"local-quick-copy",children:[
            jsx("span",{className:"local-quick-title",children:highlight(title)}),
            detail && jsx("span",{className:"local-quick-sub",children:highlight(detail)})]})]},item.id);
    }

    const namedGroupIds = new Set(namedGroups.map(group => group.id));
    const relatedGroups = groups.filter(group => !namedGroupIds.has(group.id));

    let dropdown = null;
    if (open && rect) {
      dropdown = n(738308).createPortal(jsx("div",{ref:panel,className:"local-quick-panel",id:resultId,style:rect,
        onKeyDown:event=>{if(event.key==="Escape"){event.stopPropagation();field.current?.focus();close()}else navigate(event)},
        children:[
          query && jsx("div",{className:"local-quick-results",children:[
            jsx("div",{className:"local-quick-label",children:"通讯录"}),
            ...people.map(person=>row(person,person.detail,()=>openContact(person))),
            people.length === 0 && jsx("div",{className:"local-quick-empty",children:pending?"正在搜索…":"没有匹配的联系人"}),
            jsx("div",{className:"local-quick-label",children:"群聊"}),
            ...namedGroups.map(group=>row(group,group.detail,()=>openChat(group.id))),
            namedGroups.length === 0 && jsx("div",{className:"local-quick-empty",children:namedGroupsPending?"正在查找群聊…":"没有匹配的群名"}),
            jsx("div",{className:"local-quick-label",children:"包含该成员的群"}),
            ...(showAllGroups ? relatedGroups : relatedGroups.slice(0,4)).map(group=>row(group,"包含："+group.person,()=>openChat(group.id))),
            relatedGroups.length > 4 && jsx("button",{type:"button",className:"local-quick-row",id:resultId+"-expand","data-active":activeRow===resultId+"-expand",onClick:()=>setShowAllGroups(!showAllGroups),
              children:showAllGroups ? "收起群聊" : `展开其余 ${relatedGroups.length-4} 个群`}),
            relatedGroups.length === 0 && jsx("div",{className:"local-quick-empty",children:pending?"正在查询…":"暂无结果，试试输入完整姓名"}),
            jsx("div",{className:"local-quick-label",children:"聊天内容"}),
            ...messages.map(message=>row(message,message.detail,()=>message.message?.chatId
              ? openChat(message.message.chatId,message.message) : openGlobal(query))),
            messages.length === 0 && jsx("div",{className:"local-quick-empty",children:messagePending?"正在查消息…":"没有匹配的聊天内容"}),
            issue && jsx("div",{className:"local-quick-empty",role:"status",children:issue})
          ]}),
          jsx("button",{type:"button",className:"local-quick-row local-quick-global",id:resultId+"-global","data-active":activeRow===resultId+"-global",onClick:()=>perform(()=>openGlobal(query)),children:"全局搜索"})
        ]}), document.body);
    }
    return jsx("div",{className:"local-quick-search",onMouseDown:event=>event.stopPropagation(),children:[
      jsx("style",{children:styles}),
      jsx("input",{ref:field,type:"search",placeholder:"搜索联系人、群和消息", "aria-label":"搜索联系人、群和消息",
        "aria-expanded":open,"aria-controls":open ? resultId : undefined,"aria-activedescendant":activeRow || undefined,value,onFocus:show,onClick:show,
        onCompositionStart:()=>setComposing(true),onCompositionEnd:()=>setComposing(false),
        onChange:event=>{setValue(event.target.value);setActiveRow("");setPeople([]);setNamedGroups([]);setGroups([]);setShowAllGroups(false);setMessages([]);setIssue("");show()},
        onKeyDown:event=>{
          if (event.nativeEvent.isComposing) return;
          if (event.key==="Escape") {event.stopPropagation();close();}
          navigate(event);
          if (event.key==="Enter" && (event.metaKey || activeRow)) {
            event.preventDefault();
            event.stopPropagation();
            if (event.metaKey) perform(()=>openGlobal(query));
            else document.getElementById(activeRow)?.click();
          }
        }}),dropdown]});
  };
})();
