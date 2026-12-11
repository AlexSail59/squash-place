export function validGame(a, b) {
  return (
    Number.isInteger(a) &&
    Number.isInteger(b) &&
    Math.min(a, b) >= 0 &&
    ((Math.max(a, b) === 11 && Math.min(a, b) <= 9) ||
      (Math.max(a, b) > 11 && Math.abs(a - b) === 2))
  );
}
export function tally(games) {
  return games.reduce(
    (s, g) => [s[0] + (g[0] > g[1]), s[1] + (g[1] > g[0])],
    [0, 0],
  );
}
export function winner(match) {
  const [a, b] = tally(match.games);
  if (match.single)
    return match.games.length ? match.players[a > b ? 0 : 1] : null;
  return a === 3 ? match.players[0] : b === 3 ? match.players[1] : null;
}
export function validateGames(games, single = false) {
  if (!Array.isArray(games) || games.length > (single ? 1 : 5)) return false;
  for (let i = 0; i < games.length; i++) {
    if (
      !Array.isArray(games[i]) ||
      games[i].length !== 2 ||
      !validGame(...games[i])
    )
      return false;
    if (i && tally(games.slice(0, i)).some((n) => n === 3)) return false;
  }
  return true;
}
export function statistics(matches, id) {
  const mine = matches.filter((m) => m.players.includes(id) && !m.single);
  const complete = mine
    .filter((m) => winner(m))
    .sort((a, b) => (a.date || "").localeCompare(b.date || ""));
  let currentStreak = 0,
    bestStreak = 0;
  for (const match of complete) {
    currentStreak = winner(match) === id ? currentStreak + 1 : 0;
    bestStreak = Math.max(bestStreak, currentStreak);
  }
  const wins = complete.filter((m) => winner(m) === id).length;
  const games = matches
    .filter((m) => m.players.includes(id))
    .flatMap((m) =>
      m.games.map((g) => (m.players[0] === id ? g : [g[1], g[0]])),
    );
  return {
    count: complete.length,
    currentStreak,
    bestStreak,
    wins,
    losses: complete.length - wins,
    rate: complete.length ? Math.round((100 * wins) / complete.length) : 0,
    gamesWon: games.filter((g) => g[0] > g[1]).length,
    points: games.reduce((s, g) => s + g[0], 0),
    form: complete.slice(-5).map((m) => winner(m) === id),
    clean: complete.some((m) => winner(m) === id && tally(m.games).includes(0)),
    comeback: complete.some(
      (m) =>
        winner(m) === id &&
        m.games.length === 5 &&
        m.games
          .slice(0, 2)
          .every((g) => (g[0] > g[1] ? m.players[0] : m.players[1]) !== id),
    ),
  };
}
