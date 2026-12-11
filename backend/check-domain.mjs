import assert from "node:assert/strict";
import { validGame, validateGames, winner, statistics } from "../domain.js";
assert(validGame(11, 9));
assert(validGame(13, 11));
assert(!validGame(11, 10));
assert(!validGame(14, 10));
assert(!validGame(-1, 11));
assert(!validGame(11.5, 9.5));
assert(
  validateGames([
    [11, 9],
    [11, 6],
    [9, 11],
    [11, 8],
  ]),
);
assert(
  !validateGames([
    [11, 9],
    [11, 6],
    [11, 8],
    [11, 9],
  ]),
);
assert(
  !validateGames(
    [
      [11, 9],
      [11, 6],
    ],
    true,
  ),
);
const pending = {
  players: ["a", "b"],
  games: [
    [11, 9],
    [8, 11],
    [11, 9],
  ],
  single: false,
};
assert.equal(winner(pending), null);
assert.equal(statistics([pending], "a").count, 0);
assert.equal(statistics([pending], "a").points, 30);
const completed = { ...pending, games: [...pending.games, [11, 8]] };
assert.equal(winner(completed), "a");
assert.equal(statistics([completed], "a").wins, 1);
assert.equal(
  statistics([{ ...completed, single: true, games: [[11, 9]] }], "a").count,
  0,
);
console.log("Проверки подсчёта геймов, матчей и незавершённых встреч пройдены");

const win = {
  ...completed,
  games: [
    [11, 9],
    [11, 8],
    [11, 7],
  ],
};
const loss = {
  ...completed,
  games: [
    [9, 11],
    [8, 11],
    [7, 11],
  ],
};
const streaks = statistics(
  [
    { ...loss, date: "2026-12-04" },
    { ...win, date: "2026-12-03" },
    { ...win, date: "2026-12-01" },
    { ...win, date: "2026-12-02" },
  ],
  "a",
);
assert.equal(streaks.bestStreak, 3);
assert.equal(streaks.currentStreak, 0);
console.log("PASS chronological winning streaks");
