import {
  registerPushWorker,
  shouldOfferPush,
  currentPushSubscription,
  pushCapability,
  enablePush,
  disablePush,
} from "./push-client.js?v=prompt-1";
import {
  validGame,
  tally,
  winner,
  validateGames,
  statistics,
} from "./domain.js?v=schedule-1";
const root = document.querySelector("#app");
const modal = document.querySelector("#modal");
const config = window.SQUASH_CONFIG;
const configured = Boolean(config.url && config.anonKey);
let inviteCode = new URLSearchParams(
  globalThis.location?.hash?.slice(1) || "",
).get("invite");
let invitationLink = "";
let notificationFeed = {
  items: [],
  preferences: {
    invitation: true,
    training: true,
    result: true,
    celebration: true,
    reminder: true,
  },
  deviceEnabled: false,
};
let notificationError = "";
const notificationRoute = new URLSearchParams(
  globalThis.location?.hash?.slice(1) || "",
).get("notification");
registerPushWorker().catch(() => {});
async function loadNotifications() {
  if (demo || !me) return;
  try {
    const subscription = await currentPushSubscription();
    notificationFeed = await rpc("sp_notification_feed", {
      p_token: token,
      p_endpoint: subscription?.endpoint || null,
    });
    notificationError = "";
  } catch {
    notificationError = "Не удалось загрузить уведомления. Повтори обновление.";
  }
}
function pushPermissionPrompt() {
  if (demo || !me || page === "notifications") return "";
  let dismissed = false;
  try {
    dismissed =
      localStorage.getItem(`sp-push-prompt-dismissed:${me.id}`) === "yes";
  } catch {}
  if (
    !shouldOfferPush({
      playerId: me.id,
      deviceEnabled: notificationFeed.deviceEnabled,
      dismissed,
    })
  )
    return "";
  return `<section class="card" aria-label="Включение уведомлений"><strong>Не пропускай игры 🔔</strong><p class="muted">Получай приглашения на игру, сообщения о начале тренировки и новые результаты.</p><div class="row"><button class="primary" data-action="push-enable">Включить</button><button data-action="push-later">Позже</button></div></section>`;
}
function notificationsPage() {
  const reason = pushCapability();
  const prefs = notificationFeed.preferences;
  return `<h1>Уведомления</h1>${notificationError ? `<div class="notice">${esc(notificationError)}</div>` : ""}<div class="card"><h2>На этом устройстве</h2><p class="muted">${notificationFeed.deviceEnabled ? "Push-уведомления включены" : "Включи push, чтобы получать сообщения, когда приложение закрыто."}</p>${reason ? `<p class="muted small">${esc(reason)}</p>` : ""}<button class="${notificationFeed.deviceEnabled ? "" : "primary"} wide" data-action="${notificationFeed.deviceEnabled ? "push-disable" : "push-enable"}" ${!notificationFeed.deviceEnabled && reason ? "disabled" : ""}>${notificationFeed.deviceEnabled ? "Отключить на этом устройстве" : "Включить уведомления"}</button></div><form id="notification-settings"><h2>Какие push получать</h2>${[
    ["invitation", "Приглашения на игру"],
    ["training", "Начало тренировки"],
    ["result", "Новые результаты"],
    ["celebration", "Поздравления и достижения"],
    ["reminder", "Напоминания об играх"],
  ]
    .map(
      ([key, label]) =>
        `<label class="form-check"><input type="checkbox" name="${key}" ${prefs[key] !== false ? "checked" : ""}>${label}</label>`,
    )
    .join(
      "",
    )}<button class="wide">Сохранить настройки</button></form><h2>Последние уведомления</h2>${notificationFeed.items.map((n) => `<div class="card"><div class="row"><strong>${n.read_at ? "" : "● "}${esc(n.title)}</strong><span class="muted small">${new Date(n.created_at).toLocaleDateString("ru-RU")}</span></div><p>${esc(n.body)}</p><button class="link" data-action="notification-open" data-id="${esc(n.id)}">${n.data.game || n.data.invitation || n.kind === "reminder" ? "Открыть расписание" : n.kind === "invitation" ? "Отметить прочитанным" : "Открыть тренировку"}</button></div>`).join("") || '<p class="empty">Здесь появятся приглашения и результаты игр.</p>'}<button class="wide" data-action="notifications-refresh">Обновить</button>`;
}
function gameDate(value) {
  return new Date(value).toLocaleString("ru-RU", {
    weekday: "short",
    day: "numeric",
    month: "long",
    hour: "2-digit",
    minute: "2-digit",
  });
}
function plannedGames() {
  return notificationFeed.games || [];
}
function canManagePlan(game) {
  return me.admin || game.organizer === me.id;
}
function gameParticipants(game) {
  return [game.organizer, ...game.recipients];
}
function canStartPlan(game) {
  return (
    game.status === "planned" &&
    gameParticipants(game).includes(me.id) &&
    new Date(game.starts_at).toDateString() === new Date().toDateString()
  );
}
function gamePlanCard(game) {
  const names = gameParticipants(game)
    .map((id) => esc(player(id).name))
    .join(" · ");
  const reminders = [
    game.remind_day ? "за сутки" : "",
    game.remind_hour ? "за час" : "",
  ]
    .filter(Boolean)
    .join(" и ");
  return `<article class="card"><div class="row"><strong>${esc(gameDate(game.starts_at))}</strong><span class="pill">${game.status === "cancelled" ? "Отменена" : game.status === "started" ? "Началась" : "Запланирована"}</span></div><p>${names}</p>${game.place ? `<p class="muted">📍 ${esc(game.place)}</p>` : ""}${game.status === "planned" ? `<p class="muted small">${reminders ? "Напоминания " + reminders : "Без напоминаний"}</p>${canStartPlan(game) ? `<button class="primary wide" data-action="planned-start" data-id="${esc(game.id)}">Начать игру</button>` : ""}${canManagePlan(game) ? `<div class="row"><button class="link" data-action="planned-edit" data-id="${esc(game.id)}">Изменить</button><button class="link danger" data-action="planned-cancel" data-id="${esc(game.id)}">Отменить игру</button></div>` : ""}` : ""}</article>`;
}
function nextGameCard() {
  const game = plannedGames()
    .filter(
      (g) =>
        g.status === "planned" &&
        gameParticipants(g).includes(me.id) &&
        new Date(g.starts_at).getTime() >= Date.now(),
    )
    .sort((a, b) => new Date(a.starts_at) - new Date(b.starts_at))[0];
  return `<h2>Ближайшая игра</h2>${game ? gamePlanCard(game) : '<p class="muted">Следующая игра пока не назначена.</p>'}<button class="wide" data-action="schedule">Расписание игр ↗</button>`;
}
function schedulePage() {
  const games = plannedGames()
    .slice()
    .sort((a, b) => new Date(a.starts_at) - new Date(b.starts_at));
  const upcoming = games.filter(
    (g) =>
      g.status === "planned" &&
      new Date(g.starts_at).getTime() > Date.now() - 4 * 60 * 60 * 1000,
  );
  const previous = games.filter((g) => !upcoming.includes(g)).reverse();
  return `<h1>Расписание</h1><button class="primary wide" data-action="invite-game">Запланировать игру</button><p class="muted small">Время указано для твоего устройства.</p>${upcoming.map(gamePlanCard).join("") || '<p class="empty">Назначьте следующую встречу на корте.</p>'}${previous.length ? `<details><summary>Прошедшие и отменённые</summary>${previous.map(gamePlanCard).join("")}</details>` : ""}<button class="wide" data-action="schedule">Обновить расписание</button>`;
}
function inviteGameForm(game = null) {
  const date = game
    ? new Date(game.starts_at)
    : new Date(Date.now() + 25 * 60 * 60 * 1000);
  const localTime = new Date(date.getTime() - date.getTimezoneOffset() * 60000)
    .toISOString()
    .slice(0, 16);
  const organizer = game?.organizer || me.id;
  show(
    `<h2>${game ? "Изменить игру" : "Запланировать игру"}</h2><form id="game-invite" data-id="${game?.id || crypto.randomUUID()}" data-version="${game?.version || ""}"><label>С кем играем · один или два друга</label>${state.players
      .filter((p) => p.id !== organizer)
      .map(
        (p) =>
          `<label class="form-check"><input type="checkbox" name="players" value="${esc(p.id)}" ${game?.recipients.includes(p.id) ? "checked" : ""}>${esc(p.avatar)} ${esc(p.name)}</label>`,
      )
      .join(
        "",
      )}<label for="game-time">Дата и время</label><input id="game-time" type="datetime-local" name="startsAt" value="${localTime}" required><label for="game-place">Место · по желанию</label><input id="game-place" name="place" maxlength="120" value="${esc(game?.place || "")}" placeholder="Название корта"><label>Напоминания</label><label class="form-check"><input type="checkbox" name="remindDay" ${game?.remind_day !== false ? "checked" : ""}>За сутки</label><label class="form-check"><input type="checkbox" name="remindHour" ${game?.remind_hour !== false ? "checked" : ""}>За час</label><p class="muted small">Если выбранный срок уже прошёл, напоминание пропускается.</p><button class="primary wide">${game ? "Сохранить изменения" : "Запланировать и пригласить"}</button></form><button class="wide" data-action="close">Отмена</button>`,
  );
}
function clearInvitation() {
  inviteCode = null;
  if (globalThis.location)
    history.replaceState(null, "", location.pathname + location.search);
}
function registrationPage() {
  root.innerHTML = `<main class="shell"><div class="login"><div class="brand"><img src="assets/icon.svg" alt="">SQUASH<br>PLACE</div><h1>Добро пожаловать<br>в клуб</h1><p class="muted center">Создай свой профиль по приглашению.</p><form id="register"><label for="register-name">Имя игрока</label><input id="register-name" name="name" required minlength="1" maxlength="40" autocomplete="username" placeholder="Как тебя зовут"><label for="register-avatar">Эмодзи профиля</label><input id="register-avatar" name="avatar" value="🙂" required maxlength="8"><label for="register-pin">Личный PIN · 6–12 цифр</label><input id="register-pin" class="login-pin" name="pin" type="password" inputmode="numeric" pattern="[0-9]{6,12}" minlength="6" maxlength="12" autocomplete="new-password" required><label for="register-confirm">Повтори PIN</label><input id="register-confirm" class="login-pin" name="confirm" type="password" inputmode="numeric" pattern="[0-9]{6,12}" minlength="6" maxlength="12" autocomplete="new-password" required><button class="primary wide">Создать профиль</button></form><button class="wide" data-action="invite-login">У меня уже есть профиль</button><p class="muted small center">Приглашение действует 7 дней и подходит для одного игрока.</p></div></main>`;
}
let demo = false,
  state = null,
  me = null,
  token = sessionStorage.getItem("sp-token"),
  page = notificationRoute ? "notifications" : "home";
let mode = localStorage.getItem("sp-input") || "quick",
  picked = 0,
  points = 8,
  busy = false,
  period = "all";
const esc = (s) =>
  String(s ?? "").replace(
    /[&<>"']/g,
    (c) =>
      ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[
        c
      ],
  );
const player = (id) =>
  state.players.find((p) => p.id === id) || { name: "Игрок", avatar: "🙂" };
const fresh = () => ({
  version: 0,
  players: [
    { id: "alex", name: "Алекс", avatar: "😎", admin: true },
    { id: "andrey", name: "Андрей", avatar: "🥷", admin: false },
    { id: "mikhail", name: "Михаил", avatar: "🐯", admin: false },
  ],
  sessions: [],
  matches: [],
});
const activeSession = () =>
  state.sessions.find((s) => !s.ended && s.players.includes(me.id));
const activeMatch = () => {
  const s = activeSession();
  return (
    s &&
    state.matches.find((m) => m.session === s.id && !m.closed && !winner(m))
  );
};
const canEdit = (m) => me.admin || m.players.includes(me.id);
function toast(text) {
  const t = document.querySelector("#toast");
  t.textContent = text;
  t.style.display = "block";
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => (t.style.display = "none"), 4000);
}
async function rpc(name, args = {}) {
  const response = await fetch(`${config.url}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: { apikey: config.anonKey, "Content-Type": "application/json" },
    body: JSON.stringify(args),
  });
  const body = await response.text();
  const data = body ? JSON.parse(body) : null;
  if (!response.ok) throw Error(data?.message || "Ошибка соединения");
  return data;
}
async function load() {
  if (demo) return;
  const result = await rpc("sp_read", { p_token: token });
  state = result.state;
  me = result.player;
  await loadNotifications();
}
async function mutate(change) {
  if (busy) return;
  busy = true;
  try {
    const next = structuredClone(state);
    change(next);
    if (demo) {
      next.version++;
      state = next;
      localStorage.setItem("sp-demo", JSON.stringify(state));
    } else {
      await rpc("sp_write", {
        p_token: token,
        p_version: state.version,
        p_state: next,
      });
      await load();
    }
    modal.close();
    render();
  } catch (e) {
    toast(e.message);
    if (!demo)
      try {
        await load();
        render();
      } catch {}
    throw e;
  } finally {
    busy = false;
  }
}
function login() {
  if (inviteCode) return registrationPage();
  root.innerHTML = `<main class="shell"><div class="login"><div class="brand"><img src="assets/icon.svg" alt="">SQUASH<br>PLACE</div><h1>Встречаемся<br>на корте</h1><p class="muted center">Твои игры. Твой прогресс.</p>${configured ? `<form id="login"><label>Имя игрока</label><input name="name" required autocomplete="username" placeholder="Алекс"><label>Личный PIN-код</label><input class="login-pin" name="pin" inputmode="numeric" type="password" pattern="[0-9]{6,12}" minlength="6" maxlength="12" required autocomplete="current-password"><button class="primary wide">Войти</button></form>` : `<div class="notice">Подключение общей базы готовится. Можно попробовать приложение с демонстрационными данными.</div>`}<button class="wide" data-action="demo">Попробовать демоверсию</button><footer class="center">SQUASH PLACE · Твой клуб сквоша</footer></div></main>`;
}
function matchCard(m) {
  const names = m.players.map((id) => esc(player(id).name));
  const score = tally(m.games);
  return `<div class="match"><div class="row"><strong>${names.join(" — ")}</strong><strong class="lime">${m.single ? m.games[0]?.join(":") || "—" : score.join(":")}</strong></div><div class="row small muted"><span>${m.date ? new Date(m.date + "T12:00:00").toLocaleDateString("ru-RU") : "Дата не указана"} · ${m.single ? "Отдельный гейм" : winner(m) ? "Завершён" : "Незавершён"}</span>${canEdit(m) ? `<button class="link" data-action="edit" data-id="${esc(m.id)}">Изменить</button>` : ""}</div><div class="chips">${m.games.map((g) => `<span class="chip small">${g.join(":")}</span>`).join("")}</div></div>`;
}
function home() {
  const stats = statistics(state.matches, me.id);
  const opponent = state.players.find((p) => p.id !== me.id);
  return `<h1>Привет, ${esc(me.name)} <span class="avatar" style="display:inline">${esc(me.avatar)}</span></h1>${!demo ? nextGameCard() : ""}<div class="card"><div class="row"><span>${esc(me.name)}</span><span>${esc(opponent?.name || "Соперник")}</span></div><div class="score"><strong class="lime">${state.matches.filter((m) => !m.single && m.players.includes(opponent?.id) && winner(m) === me.id).length}</strong><span class="muted">:</span><strong class="blue">${state.matches.filter((m) => !m.single && m.players.includes(me.id) && winner(m) === opponent?.id).length}</strong></div><p class="muted small center">Победы в личных встречах</p></div><div class="grid"><div class="card"><div class="number">${stats.count}</div><span class="muted">матчей</span></div><div class="card"><div class="number lime">${stats.rate}%</div><span class="muted">побед</span></div></div><h2>Текущая форма</h2><div class="chips">${stats.form.map((w) => `<span class="chip ${w ? "lime" : "blue"}">${w ? "● Победа" : "● Поражение"}</span>`).join("") || '<span class="muted">Первый матч ещё впереди</span>'}</div><button class="primary wide" data-action="${activeSession() ? "resume" : "start"}">${activeSession() ? "Продолжить тренировку" : "Начать тренировку"} ↗</button>${!demo ? '<button class="wide" data-action="invite-game">Пригласить на игру</button>' : ""}<h2>Последние матчи</h2>${state.matches.slice(-3).reverse().map(matchCard).join("") || '<p class="empty">Здесь появятся ваши результаты</p>'}`;
}
function playing() {
  const s = activeSession();
  if (!s)
    return `<h1>На корт?</h1><p class="muted">Выбери участников и начни тренировку.</p><button class="primary wide" data-action="start">Новая тренировка</button>`;
  const m = activeMatch();
  const elapsed = Math.floor((Date.now() - s.started) / 60000);
  return `<div class="row"><h1>Тренировка</h1>${s.timer ? `<span class="pill" data-timer>${elapsed} мин</span>` : ""}</div>${s.players.length === 3 ? `<div class="notice">${s.rotation === "winner" ? "Победитель остаётся" : "По кругу"} · по одному гейму</div>` : ""}${m ? gameView(m) : `<div class="card center"><h2>Матч завершён</h2><p class="muted">Готовы продолжить?</p><button class="primary wide" data-action="next">${s.players.length === 3 ? "Следующая пара" : "Реванш"}</button></div>`}<button class="wide" data-action="end">Завершить тренировку</button><h2>Результаты тренировки</h2>${state.matches
    .filter((m) => m.session === s.id)
    .slice()
    .reverse()
    .map(matchCard)
    .join("")}`;
}
function gameView(m) {
  const ps = m.players.map(player),
    score = tally(m.games);
  return `<div class="card"><div class="score"><div class="player"><span class="avatar">${esc(ps[0].avatar)}</span><span>${esc(ps[0].name)}</span></div><strong class="lime">${score[0]}</strong><span>:</span><strong class="blue">${score[1]}</strong><div class="player"><span class="avatar">${esc(ps[1].avatar)}</span><span>${esc(ps[1].name)}</span></div></div><p class="center muted">${m.single ? "Отдельный гейм" : `Гейм ${m.games.length + 1}`}</p></div>${canEdit(m) ? `<div class="tabs"><button class="${mode === "quick" ? "active" : ""}" data-action="mode" data-mode="quick">Быстрый</button><button class="${mode === "manual" ? "active" : ""}" data-action="mode" data-mode="manual">Вручную</button></div><form id="game">${mode === "quick" ? `<label>Победитель гейма</label><div class="grid">${ps.map((p, i) => `<button type="button" class="${picked === i ? "selected" : ""}" data-action="pick" data-index="${i}">${esc(p.avatar)} ${esc(p.name)}</button>`).join("")}</div><label>Очки проигравшего</label><div class="points">${Array.from({ length: 10 }, (_, i) => `<button type="button" class="${points === i ? "selected" : ""}" data-action="point" data-index="${i}">${i}</button>`).join("")}</div><input name="loser" aria-label="Очки проигравшего" inputmode="numeric" type="number" min="0" max="999" value="${points}"><p class="center muted">Результат <b>${quickScore().join(":")}</b></p>` : `<div class="grid"><label>${esc(ps[0].name)}<input name="a" type="number" inputmode="numeric" min="0" max="999" required></label><label>${esc(ps[1].name)}<input name="b" type="number" inputmode="numeric" min="0" max="999" required></label></div>`}<button class="primary wide">Сохранить гейм</button></form>` : '<p class="muted center">Наблюдение за матчем</p>'}`;
}
function quickScore() {
  const win = points < 10 ? 11 : points + 2;
  return picked === 0 ? [win, points] : [points, win];
}
function statsPage() {
  const cutoff =
    period === "month"
      ? new Date(new Date().getFullYear(), new Date().getMonth(), 1)
      : period === "year"
        ? new Date(new Date().getFullYear(), 0, 1)
        : null;
  const matches = state.matches.filter(
    (m) => !cutoff || (m.date && new Date(m.date + "T12:00:00") >= cutoff),
  );
  const st = statistics(matches, me.id);
  return `<h1>Статистика</h1><label>Период</label><select id="period"><option value="all" ${period === "all" ? "selected" : ""}>Всё время</option><option value="year" ${period === "year" ? "selected" : ""}>Этот год</option><option value="month" ${period === "month" ? "selected" : ""}>Этот месяц</option></select><div class="card"><div class="number lime">${st.rate}%</div><p class="muted">побед в завершённых матчах</p><div class="row"><span>${st.wins} побед</span><span>${st.losses} поражений</span></div><div class="chart" aria-label="Последние результаты">${st.form.map((w) => `<i style="height:${w ? 90 : 35}%;background:${w ? "var(--lime)" : "var(--blue)"}"></i>`).join("")}</div></div><div class="grid"><div class="card"><div class="number">${st.gamesWon}</div>геймов выиграно</div><div class="card"><div class="number">${st.points}</div>очков набрано</div></div><h2>Игроки</h2>${state.players
    .map((p) => {
      const s = statistics(matches, p.id);
      return `<div class="match row"><strong>${esc(p.avatar)} ${esc(p.name)}</strong><span>${s.wins} / ${s.count} · ${s.rate}%</span></div>`;
    })
    .join("")}<h2>Достижения</h2><div class="grid">${[
    [st.wins, "🏆", "Первая победа"],
    [st.clean, "⚡", "Всухую"],
    [st.comeback, "🔥", "Камбэк"],
    [st.bestStreak >= 3, "🔥", "Три победы подряд"],
    [st.bestStreak >= 5, "👑", "Пять побед подряд"],
  ]
    .map(
      ([yes, icon, label]) =>
        `<div class="badge" style="opacity:${yes ? 1 : 0.35}"><b>${icon}</b>${label}</div>`,
    )
    .join("")}</div>`;
}
function profile() {
  return `<h1>${esc(me.avatar)} ${esc(me.name)}</h1><span class="pill">${me.admin ? "Администратор" : "Игрок"}</span><form id="profile"><label>Имя</label><input name="name" maxlength="40" value="${esc(me.name)}" required><label>Эмодзи</label><input name="avatar" maxlength="8" value="${esc(me.avatar)}" required><button class="primary wide">Сохранить профиль</button></form>${!demo ? '<button class="wide" data-action="pin">Изменить PIN-код</button>' : ""}${me.admin ? `${!demo ? '<button class="primary wide" data-action="invite">Пригласить игрока</button>' : ""}<button class="wide" data-action="player">Добавить игрока вручную</button>` : ""}${!demo ? '<button class="wide" data-action="schedule">Расписание игр</button><button class="wide" data-action="notifications">Уведомления</button>' : ""}<button class="wide" data-action="export">Экспортировать историю</button><button class="wide" data-action="logout">Выйти</button>`;
}
function render() {
  if (!me) return login();
  const views = {
    home,
    play: playing,
    history: () =>
      `<div class="row"><h1>История</h1><button class="link" data-action="past">+ Добавить</button></div>${
        state.sessions
          .slice()
          .reverse()
          .map(
            (s) =>
              `<h2>${esc(s.date || "Дата не указана")}</h2>${state.matches
                .filter((m) => m.session === s.id)
                .map(matchCard)
                .join(
                  "",
                )}<button class="link" data-action="share" data-id="${esc(s.id)}">Поделиться итогами ↗</button>`,
          )
          .join("") || '<p class="empty">История тренировок пока пуста</p>'
      }`,
    stats: statsPage,
    notifications: notificationsPage,
    schedule: schedulePage,
    profile,
  };
  root.innerHTML = `<main class="shell"><header><div class="brand"><img src="assets/icon.svg" alt="">SQUASH<br>PLACE</div>${!demo ? `<button class="link" data-action="notifications" aria-label="Уведомления">🔔 ${notificationFeed.items.filter((n) => !n.read_at).length || ""}</button>` : ""}<span class="status">${demo ? "ДЕМО · на этом устройстве" : navigator.onLine ? "● Синхронизировано" : "Нет соединения"}</span></header>${demo ? '<div class="notice">Демонстрация · результаты сохраняются только в этом браузере</div>' : ""}${pushPermissionPrompt()}${views[page]()}</main><nav class="nav">${[
    ["home", "⌂", "Главная"],
    ["history", "◷", "История"],
    ["play", "↗", "Играть"],
    ["stats", "▥", "Статистика"],
    ["profile", "♙", "Профиль"],
  ]
    .map(
      ([key, icon, label]) =>
        `<button data-action="nav" data-page="${key}" class="${key === page ? "on" : ""} ${key === "play" ? "play" : ""}"><b>${icon}</b>${label}</button>`,
    )
    .join("")}</nav>`;
}
function show(html) {
  modal.innerHTML = html;
  modal.showModal();
}
function startForm(past = false, planned = null) {
  show(
    `<h2>${past ? "Прошедшая" : "Новая"} тренировка</h2><form id="start" data-historical="${past}" data-planned-game="${planned?.id || ""}"><label>Дата</label><input type="date" name="date" value="${new Date().toLocaleDateString("en-CA")}" required><label>Участники · 2 или 3</label>${state.players.map((p) => `<label class="form-check"><input type="checkbox" name="players" value="${esc(p.id)}" ${(planned ? gameParticipants(planned).includes(p.id) : p.id === me.id) ? "checked" : ""}>${esc(p.avatar)} ${esc(p.name)}</label>`).join("")}<label>Ротация втроём</label><select name="rotation"><option value="round">По кругу</option><option value="winner">Победитель остаётся</option></select><label class="form-check"><input type="checkbox" name="timer">Показывать таймер</label><button class="primary wide">${past ? "Создать и внести счёт" : "Начать"}</button></form><button class="wide" data-action="close">Отмена</button>`,
  );
}
function newMatch(s, ids) {
  return {
    id: crypto.randomUUID(),
    session: s.id,
    date: s.date,
    players: ids,
    games: [],
    single: s.players.length === 3,
    closed: false,
  };
}
async function action(a, el) {
  if (a === "schedule" && !demo) {
    await loadNotifications();
    page = "schedule";
    render();
  }
  if (
    [
      "planned-edit",
      "planned-cancel",
      "planned-start",
      "planned-cancel-confirm",
    ].includes(a)
  ) {
    const game = plannedGames().find((g) => g.id === el.dataset.id);
    if (!game) throw Error("Обновите расписание");
    if (a === "planned-edit") inviteGameForm(game);
    if (a === "planned-cancel")
      show(
        `<h2>Отменить игру?</h2><p>${esc(gameDate(game.starts_at))}</p><p class="muted">Участники получат сообщение об отмене.</p><button class="wide danger" data-action="planned-cancel-confirm" data-id="${esc(game.id)}">Отменить игру</button><button class="wide" data-action="close">Оставить</button>`,
      );
    if (a === "planned-cancel-confirm") {
      try {
        await rpc("sp_cancel_planned_game", {
          p_token: token,
          p_id: game.id,
          p_version: game.version,
        });
      } finally {
        await loadNotifications();
        modal.close();
        render();
      }
      toast("Игра отменена");
    }
    if (a === "planned-start") {
      if (activeSession()) {
        page = "play";
        render();
        toast("У тебя уже идёт тренировка");
      } else startForm(false, game);
    }
  }
  if (a === "push-later") {
    try {
      localStorage.setItem(`sp-push-prompt-dismissed:${me.id}`, "yes");
    } catch {}
    render();
  }
  if (a === "invite-game" && !demo) inviteGameForm();
  if (a === "notifications" || a === "notifications-refresh") {
    if (demo) return;
    await loadNotifications();
    page = "notifications";
    render();
  }
  if (a === "push-enable" || a === "push-disable") {
    el.disabled = true;
    try {
      if (a === "push-enable")
        await enablePush(rpc, token, config.vapidPublicKey);
      else await disablePush(rpc, token);
      await loadNotifications();
      render();
      toast(
        a === "push-enable"
          ? "Уведомления включены"
          : "Уведомления отключены на этом устройстве",
      );
    } catch (error) {
      render();
      throw error;
    } finally {
      el.disabled = false;
    }
  }
  if (a === "notification-open") {
    const notification = notificationFeed.items.find(
      (n) => n.id === el.dataset.id,
    );
    if (!notification) return;
    await rpc("sp_read_notification", {
      p_token: token,
      p_id: notification.id,
    });
    await loadNotifications();
    if (
      notification.data.game ||
      notification.data.invitation ||
      notification.kind === "reminder"
    )
      page = "schedule";
    else if (notification.kind !== "invitation")
      page =
        activeSession()?.id === notification.data.session ? "play" : "history";
    render();
  }
  if (a === "invite") {
    if (demo || !me?.admin) return;
    el.disabled = true;
    try {
      const invitation = await rpc("sp_create_invite", { p_token: token });
      const url = new URL(location.href);
      url.search = "";
      url.hash = new URLSearchParams({ invite: invitation.code }).toString();
      invitationLink = url.href;
      const expires = new Date(invitation.expires).toLocaleDateString("ru-RU");
      show(
        `<h2>Пригласить игрока</h2><p>Отправь другу ссылку. Он сам выберет имя, эмодзи и личный PIN.</p><p class="muted small">Для одного игрока · до ${esc(expires)}</p><label for="invite-link">Ссылка-приглашение</label><input id="invite-link" value="${esc(invitationLink)}" readonly><button class="primary wide" data-action="share-invite">Отправить приглашение</button><button class="wide" data-action="copy-invite">Скопировать ссылку</button><button class="wide" data-action="close">Готово</button>`,
      );
    } finally {
      el.disabled = false;
    }
  }
  if (a === "share-invite" || a === "copy-invite") {
    if (!invitationLink) return;
    try {
      if (a === "share-invite" && navigator.share) {
        await navigator.share({
          title: "Приглашение в Squash Place",
          text: "Присоединяйся к Squash Place — создай профиль и будем играть вместе!",
          url: invitationLink,
        });
      } else {
        await navigator.clipboard.writeText(invitationLink);
        toast("Ссылка скопирована");
      }
    } catch (error) {
      if (error.name !== "AbortError")
        toast("Выдели и скопируй ссылку из поля приглашения");
    }
  }
  if (a === "invite-login") {
    clearInvitation();
    if (configured && token) {
      await load();
      render();
    } else login();
  }
  if (a === "demo") {
    demo = true;
    try {
      state = JSON.parse(localStorage.getItem("sp-demo")) || fresh();
    } catch {
      state = fresh();
    }
    me = state.players[0];
    render();
  }
  if (a === "nav") {
    page = el.dataset.page;
    render();
  }
  if (a === "start" || a === "past") {
    if (activeSession()) {
      page = "play";
      render();
      toast("Сначала завершите текущую тренировку");
    } else startForm(a === "past");
  }
  if (a === "resume") {
    page = "play";
    render();
  }
  if (a === "close") modal.close();
  if (a === "mode") {
    mode = el.dataset.mode;
    localStorage.setItem("sp-input", mode);
    render();
  }
  if (a === "pick") {
    picked = Number(el.dataset.index);
    render();
  }
  if (a === "point") {
    points = Number(el.dataset.index);
    render();
  }
  if (a === "logout") {
    if (!demo) {
      try {
        await disablePush(rpc, token);
      } catch {
        toast("Подписка устройства отключена локально");
      }
    }
    notificationFeed = {
      items: [],
      preferences: {
        invitation: true,
        training: true,
        result: true,
        celebration: true,
        reminder: true,
      },
      deviceEnabled: false,
    };
    sessionStorage.removeItem("sp-token");
    token = null;
    me = null;
    demo = false;
    login();
  }
  if (a === "next") {
    const s = activeSession();
    await mutate((next) => {
      const previous = next.matches.filter((m) => m.session === s.id).at(-1);
      let ids = s.players.slice(0, 2);
      if (s.players.length === 3) {
        const resting = s.players.find((id) => !previous.players.includes(id));
        ids =
          s.rotation === "winner"
            ? [winner(previous) || previous.players[0], resting]
            : [previous.players[1], resting];
      }
      next.matches.push(newMatch(s, ids));
    });
  }
  if (a === "end") {
    show(
      '<h2>Завершить тренировку?</h2><p class="muted">У незавершённого матча сохранятся сыгранные геймы и очки.</p><button class="primary wide" data-action="end-confirm">Завершить</button><button class="wide" data-action="close">Продолжить играть</button>',
    );
  }
  if (a === "end-confirm") {
    const s = activeSession();
    await mutate((next) => {
      next.sessions.find((x) => x.id === s.id).ended = Date.now();
      next.matches
        .filter((m) => m.session === s.id && !winner(m) && canEdit(m))
        .forEach((m) => (m.closed = true));
    });
    page = "history";
    render();
  }
  if (a === "edit") {
    const m = state.matches.find((m) => m.id === el.dataset.id);
    if (!canEdit(m)) return;
    show(
      `<h2>Изменить результат</h2><form id="edit" data-id="${esc(m.id)}"><label>Дата</label><input type="date" name="date" value="${esc(m.date || "")}"><label>Геймы · по одному на строку</label><textarea name="games" rows="6" style="width:100%;font:inherit;background:#101112;color:white;padding:15px;border:1px solid #444;border-radius:12px">${m.games.map((g) => g.join(":")).join("\n")}</textarea><button class="primary wide">Сохранить</button></form><button class="wide danger" data-action="delete" data-id="${esc(m.id)}">Удалить матч</button><button class="wide" data-action="close">Отмена</button>`,
    );
  }
  if (a === "delete") {
    const id = el.dataset.id;
    show(
      `<h2>Удалить матч?</h2><p class="muted">Результат исчезнет из статистики.</p><button class="wide danger" data-action="delete-confirm" data-id="${esc(id)}">Удалить</button><button class="wide" data-action="close">Отмена</button>`,
    );
  }
  if (a === "delete-confirm")
    await mutate((next) => {
      const m = next.matches.find((m) => m.id === el.dataset.id);
      if (!canEdit(m)) throw Error("Нет доступа");
      next.matches = next.matches.filter((x) => x.id !== m.id);
    });
  if (a === "export") {
    const blob = new Blob([JSON.stringify(state, null, 2)], {
      type: "application/json",
    });
    const link = document.createElement("a");
    link.href = URL.createObjectURL(blob);
    link.download = "squash-place.json";
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 1000);
  }
  if (a === "player")
    show(
      '<h2>Новый игрок</h2><form id="player"><label>Имя</label><input name="name" maxlength="40" required><label>Эмодзи</label><input name="avatar" value="🙂" maxlength="8"><label>Личный PIN · 6–12 цифр</label><input name="pin" type="password" inputmode="numeric" pattern="[0-9]{6,12}" required><button class="primary wide">Добавить</button></form><button class="wide" data-action="close">Отмена</button>',
    );
  if (a === "pin")
    show(
      '<h2>Новый PIN</h2><form id="pin"><label>6–12 цифр</label><input name="pin" type="password" inputmode="numeric" pattern="[0-9]{6,12}" required><button class="primary wide">Сохранить</button></form><button class="wide" data-action="close">Отмена</button>',
    );
  if (a === "share") {
    const s = state.sessions.find((s) => s.id === el.dataset.id);
    const text =
      `Squash Place · ${s.date || "Тренировка"}\n` +
      state.matches
        .filter((m) => m.session === s.id)
        .map(
          (m) =>
            `${m.players.map((id) => player(id).name).join(" — ")} ${m.single ? m.games[0]?.join(":") : tally(m.games).join(":")}\n${m.games.map((g) => g.join(":")).join(", ")}`,
        )
        .join("\n");
    try {
      if (navigator.share)
        await navigator.share({ title: "Squash Place", text });
      else {
        await navigator.clipboard.writeText(text);
        toast("Итоги скопированы");
      }
    } catch (e) {
      if (e.name !== "AbortError") toast("Не удалось поделиться");
    }
  }
}
document.addEventListener("click", (e) => {
  const el = e.target.closest("[data-action]");
  if (el) action(el.dataset.action, el).catch((e) => toast(e.message));
});
document.addEventListener("change", (e) => {
  if (e.target.id === "period") {
    period = e.target.value;
    render();
  }
  if (e.target.name === "loser") {
    points = Number(e.target.value);
    render();
  }
});
document.addEventListener("submit", async (e) => {
  e.preventDefault();
  const f = e.target,
    d = new FormData(f),
    button = f.querySelector("button");
  button.disabled = true;
  try {
    if (f.id === "game-invite") {
      const recipients = d.getAll("players");
      if (recipients.length < 1 || recipients.length > 2)
        throw Error("Выберите одного или двух друзей");
      const starts = new Date(d.get("startsAt"));
      if (!Number.isFinite(starts.getTime()))
        throw Error("Укажите дату и время");
      const editing = Boolean(f.dataset.version);
      try {
        await rpc(editing ? "sp_update_planned_game" : "sp_plan_game", {
          p_token: token,
          p_id: f.dataset.id,
          ...(editing ? { p_version: Number(f.dataset.version) } : {}),
          p_recipients: recipients,
          p_starts_at: starts.toISOString(),
          p_place: String(d.get("place") || "").trim(),
          p_remind_day: d.has("remindDay"),
          p_remind_hour: d.has("remindHour"),
        });
      } catch (error) {
        await loadNotifications();
        throw error;
      }
      await loadNotifications();
      modal.close();
      page = "schedule";
      render();
      toast(
        editing
          ? "План игры обновлён"
          : "Игра запланирована, приглашения отправлены",
      );
    }
    if (f.id === "notification-settings") {
      await rpc("sp_notification_preferences_v2", {
        p_token: token,
        p_invitation: d.has("invitation"),
        p_training: d.has("training"),
        p_result: d.has("result"),
        p_celebration: d.has("celebration"),
        p_reminder: d.has("reminder"),
      });
      await loadNotifications();
      render();
      toast("Настройки уведомлений сохранены");
    }
    if (f.id === "register") {
      if (d.get("pin") !== d.get("confirm"))
        throw Error("PIN-коды не совпадают");
      if (token) {
        try {
          await disablePush(rpc, token);
        } catch {}
      }
      const session = await rpc("sp_accept_invite", {
        p_invite: inviteCode,
        p_name: String(d.get("name")).trim(),
        p_avatar: String(d.get("avatar")).trim(),
        p_pin: d.get("pin"),
      });
      token = session;
      sessionStorage.setItem("sp-token", token);
      clearInvitation();
      await load();
      page = notificationRoute ? "notifications" : "home";
      render();
      toast("Профиль создан. Добро пожаловать!");
    }
    if (f.id === "login") {
      if (token) {
        try {
          await disablePush(rpc, token);
        } catch {}
      }
      const r = await rpc("sp_login", {
        p_name: d.get("name"),
        p_pin: d.get("pin"),
      });
      if (!r) throw Error("Неверное имя или PIN. Повторите позже.");
      token = r;
      sessionStorage.setItem("sp-token", token);
      await load();
      render();
    }
    if (f.id === "start") {
      let ids = d.getAll("players");
      if (!me.admin && ids.includes(me.id))
        ids = [me.id, ...ids.filter((id) => id !== me.id)];
      if (ids.length < 2 || ids.length > 3)
        throw Error("Выберите 2 или 3 игроков");
      if (!me.admin && !ids.includes(me.id))
        throw Error("Добавьте себя в тренировку");
      await mutate((next) => {
        const s = {
          id: crypto.randomUUID(),
          players: ids,
          date: d.get("date"),
          rotation: d.get("rotation"),
          timer: d.has("timer"),
          historical: f.dataset.historical === "true",
          plannedGame: f.dataset.plannedGame || null,
          started: Date.now(),
          ended: null,
        };
        next.sessions.push(s);
        next.matches.push(newMatch(s, ids.slice(0, 2)));
      });
      page = "play";
      render();
    }
    if (f.id === "game") {
      const m = activeMatch();
      const games =
        mode === "quick"
          ? ((points = Number(d.get("loser"))), quickScore())
          : [Number(d.get("a")), Number(d.get("b"))];
      if (!validGame(...games))
        throw Error("Гейм до 11 очков, после 10:10 — разница 2");
      await mutate((next) => {
        const match = next.matches.find((x) => x.id === m.id);
        if (!canEdit(match) || winner(match) || match.closed)
          throw Error("Матч уже завершён");
        match.games.push(games);
        if (winner(match)) match.closed = true;
        if (!validateGames(match.games, match.single))
          throw Error("Проверьте геймы");
      });
    }
    if (f.id === "edit") {
      const games = String(d.get("games"))
        .trim()
        .split("\n")
        .filter(Boolean)
        .map((line) => line.trim().split(":").map(Number));
      const m = state.matches.find((m) => m.id === f.dataset.id);
      if (!validateGames(games, m.single))
        throw Error("Проверьте счёт геймов и порядок завершения матча");
      await mutate((next) => {
        const match = next.matches.find((x) => x.id === m.id);
        if (!canEdit(match)) throw Error("Нет доступа");
        match.games = games;
        match.date = d.get("date");
      });
    }
    if (f.id === "profile") {
      await mutate((next) => {
        const p = next.players.find((p) => p.id === me.id);
        p.name = String(d.get("name")).trim();
        p.avatar = String(d.get("avatar")).trim();
      });
      me = state.players.find((p) => p.id === me.id);
      render();
    }
    if (f.id === "player") {
      if (demo)
        await mutate((next) =>
          next.players.push({
            id: crypto.randomUUID(),
            name: d.get("name"),
            avatar: d.get("avatar"),
            admin: false,
          }),
        );
      else {
        await rpc("sp_add_player", {
          p_token: token,
          p_name: d.get("name"),
          p_avatar: d.get("avatar"),
          p_pin: d.get("pin"),
        });
        await load();
        modal.close();
        render();
      }
    }
    if (f.id === "pin") {
      await rpc("sp_change_pin", { p_token: token, p_pin: d.get("pin") });
      modal.close();
      toast("PIN обновлён");
    }
  } catch (e) {
    toast(e.message);
  } finally {
    button.disabled = false;
  }
});
if (inviteCode) {
  registrationPage();
} else if (configured && token) {
  load()
    .then(render)
    .catch(() => {
      sessionStorage.removeItem("sp-token");
      login();
    });
} else login();
setInterval(async () => {
  if (
    !demo &&
    me &&
    !busy &&
    !modal.open &&
    document.visibilityState === "visible"
  ) {
    try {
      const before = state.version;
      const beforeNotifications = JSON.stringify(notificationFeed);
      await load();
      if (
        state.version !== before ||
        JSON.stringify(notificationFeed) !== beforeNotifications
      )
        render();
    } catch {
      const status = document.querySelector(".status");
      if (status) status.textContent = "Нет связи · повторяем";
    }
  }
}, 4000);

setInterval(() => {
  const timer = document.querySelector("[data-timer]");
  const session = me && activeSession();
  if (timer && session)
    timer.textContent = `${Math.floor((Date.now() - session.started) / 60000)} мин`;
}, 1000);

globalThis.addEventListener?.("hashchange", async () => {
  if (!new URLSearchParams(location.hash.slice(1)).has("notification")) return;
  page = "notifications";
  if (me) {
    await loadNotifications();
    render();
  }
});
