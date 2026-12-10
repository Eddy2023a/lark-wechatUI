// Runs inside the existing message-list module and uses Feishu's avatar renderer.
const R = o;
const jsx = a.jsx;
const cache = new Map();
const refreshAfter = 24 * 60 * 60 * 1000;
let database;
function mosaicDatabase() {
  if (!database) database = new Promise((resolve, reject) => {
    const request = indexedDB.open("local-feishu-group-avatars", 1);
    request.onupgradeneeded = () => request.result.createObjectStore("mosaics");
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  });
  return database;
}
async function loadMosaic(chatId) {
  try {
    const db = await mosaicDatabase();
    return await new Promise((resolve, reject) => {
      const request = db.transaction("mosaics").objectStore("mosaics").get(chatId);
      request.onsuccess = () => resolve(request.result || null);
      request.onerror = () => reject(request.error);
    });
  } catch {
    return null;
  }
}
async function saveMosaic(chatId, members) {
  if (!members.length) return;
  try {
    const db = await mosaicDatabase();
    const transaction = db.transaction("mosaics", "readwrite");
    transaction.objectStore("mosaics").put({savedAt: Date.now(), members}, chatId);
  } catch {}
}
const retryAfter = 5 * 60 * 1000;
let pending = Promise.resolve();

function orderedPeople(result, chatId) {
  const owner = result.chats?.[chatId]?.ownerId;
  if (!owner) return {};
  const people = (result.chatters || []).filter(person => person.type === s.cCf.USER);
  return { owner, people };
}

function refresh(chatId) {
  const previous = cache.get(chatId);
  if (previous && Date.now() < previous.expires) return previous.promise;
  const promise = pending.then(async () => {
    try {
      const api = requireChatApi();
      const result = await api.getChatChatters(chatId, true);
      const roster = orderedPeople(result, chatId);
      if (!roster.owner) throw Error("Group owner unavailable");
      let leader = roster.people.find(person => String(person.id) === String(roster.owner));
      if (!leader) {
        const subset = await api.mGetChatChattersByIds({chatId, chatterIds: [roster.owner]});
        leader = subset.chatters?.[roster.owner];
      }
      if (!leader) throw Error("Group owner avatar unavailable");
      const members = [...new Map([leader, ...roster.people].map(person => [
        String(person.id), person
      ])).values()].slice(0, 60).map(person => ({
        id: person.id,
        key: person.avatarKey || person.avatar?.key || ""
      }));
      return members;
    } catch {
      const entry = cache.get(chatId);
      if (entry) entry.expires = Date.now() + retryAfter;
      return previous ? await previous.promise : [];
    }
  });
  pending = promise.then(() => new Promise(resolve => setTimeout(resolve, 350)));
  cache.set(chatId, {promise, expires: Date.now() + refreshAfter});
  return promise;
}

function useGroupMosaic(chatId, extent) {
  const [value, setValue] = R.useState(null);
  const [selection, setSelection] = R.useState(null);
  const probe = R.useRef(null);
  const [storedMosaic, setStoredMosaic] = R.useState(null);
  const cached = storedMosaic?.chatId === chatId ? storedMosaic.value : null;
  const candidates = value?.chatId === chatId ? value.members : null;
  R.useEffect(() => {
    if (!candidates || candidates.length < 10) return;
    let attempts = 0;
    const scan = () => {
      if (!probe.current) return;
      const photos = [];
      let pending = 0;
      for (const cell of probe.current.children) {
        const image = cell.querySelector("img");
        if (!image || !image.complete || !image.naturalWidth) {
          pending++;
          continue;
        }
        if (isPhoto(image)) photos.push(cell.dataset.member);
      }
      if (photos.length >= 9 && (pending === 0 || attempts >= 20)) {
        const ids = photos.slice(0, 9);
        setSelection({candidates, ids});
        saveMosaic(chatId, ids.map(id => candidates.find(member => String(member.id) === id)));
        clearInterval(timer);
      } else if (++attempts >= 25) {
        setSelection({candidates, ids: null});
        saveMosaic(chatId, candidates.slice(0, 9));
        clearInterval(timer);
      }
    };
    const timer = setInterval(scan, 250);
    return () => clearInterval(timer);
  }, [candidates, chatId]);
  R.useEffect(() => {
    if (!chatId) return;
    let active = true;
    let timer;
    const update = async () => {
      const stored = await loadMosaic(chatId);
      if (!active) return;
      if (stored) setStoredMosaic({chatId, value: stored});
      const remaining = stored ? stored.savedAt + refreshAfter - Date.now() : 0;
      if (remaining > 0) {
        if (active) timer = setTimeout(update, remaining);
        return;
      }
      const members = await refresh(chatId);
      if (!active) return;
      if (members.length) {
        setValue({chatId, members});
        if (members.length < 10) saveMosaic(chatId, members);
      }
      timer = setTimeout(update, refreshAfter);
    };
    update();
    return () => {
      active = false;
      clearTimeout(timer);
    };
  }, [chatId]);
  const result = candidates && selection?.candidates === candidates ? selection : null;
  const members = result?.ids
    ? result.ids.map(id => candidates.find(member => String(member.id) === id))
    : candidates?.slice(0, 9) || cached?.members;
  if (!chatId || !members?.length) return null;
  const layouts = [[], [1], [2], [1, 2], [2, 2], [2, 3], [3, 3], [1, 3, 3], [2, 3, 3], [3, 3, 3]];
  const columns = members.length > 4 ? 3 : 2;
  const size = Math.floor((extent - 6 - (columns - 1)) / columns);
  let offset = 0;
  const mosaic = jsx("span", {
    className: "local-group-avatar-mosaic",
    style: {"--local-group-extent": extent + "px"},
    "aria-hidden": true,
    children: layouts[members.length].map((count, index) => {
      const row = members.slice(offset, offset += count);
      return jsx("span", {
        className: "local-group-avatar-row",
        children: row.map(person => jsx("span", {
          className: "local-group-avatar-tile",
          style: { "--local-group-tile": size + "px" },
          children: avatarTile(person, size)
        }, person.id))
      }, index);
    })
  });
  if (result || !candidates || candidates.length < 10) return mosaic;
  return jsx(R.Fragment, {children: [mosaic, jsx("span", {
    ref: probe,
    className: "local-group-avatar-probe",
    "aria-hidden": true,
    children: candidates.map(person => jsx("span", {
      "data-member": String(person.id),
      children: avatarTile(person, 24)
    }, person.id))
  })]});
}

function avatarTile(person, size) {
  const Avatar = requireChatterAvatar();
  return jsx(Avatar, {
    chatterId: person.id, avatarKey: person.key, size, disablePreload: true, isShowMedal: false
  });
}

function isPhoto(image) {
  try {
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = 24;
    const context = canvas.getContext("2d", {willReadFrequently: true});
    context.drawImage(image, 0, 0, 24, 24);
    const pixels = context.getImageData(0, 0, 24, 24).data;
    let pale = 0;
    let edgePale = 0;
    let edgeCount = 0;
    const background = new Map();
    for (let y = 1; y < 23; y++) for (let x = 1; x < 23; x++) {
      const at = (y * 24 + x) * 4;
      const [r, g, b, alpha] = pixels.subarray(at, at + 4);
      if (alpha < 200) continue;
      const edge = x < 5 || x > 18 || y < 5 || y > 18;
      const white = Math.min(r, g, b) > 204 && Math.max(r, g, b) - Math.min(r, g, b) < 38;
      if (white) pale++;
      if (edge) {
        edgeCount++;
        if (white) edgePale++;
        const bin = [r, g, b].map(channel => Math.floor(channel / 32)).join(",");
        background.set(bin, (background.get(bin) || 0) + 1);
      }
    }
    if (!edgeCount) return false;
    const counts = [...background.values()].sort((a, b) => b - a);
    const coverage = ((counts[0] || 0) + (counts[1] || 0) + (counts[2] || 0)) / edgeCount;
    const looksLikeText = coverage > 0.79 && pale >= 9 && edgePale < Math.max(3, pale * 0.25);
    if (looksLikeText) return false;
    return coverage < 0.67;
  } catch {
    return false;
  }
}
