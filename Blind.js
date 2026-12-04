.pragma library
// Blind tests of two presets: who is A in which round, and what the answers show.

var rounds = 10

// Each preset is A in half of the rounds, in a random order.
function plan(names) {
  var list = []
  for (var i = 0; i < rounds; i++) list.push(i % 2 ? { a: names[1], b: names[0] } : { a: names[0], b: names[1] })
  for (i = list.length - 1; i > 0; i--) {
    var j = Math.floor(Math.random() * (i + 1)), t = list[i]
    list[i] = list[j]
    list[j] = t
  }
  return list
}

// answers: "a", "b" or "" (no preference), one for each round played.
// How often each preset was picked, most first, and how sure the favourite is:
//   "clear"  guessing gets this far under 5% of the time     "lean"  under 20%
//   "none"   no different from guessing                      "alike" never a preference
//   "rare"   seldom a preference                             "few"   stopped too early
function verdict(names, plan, answers) {
  var picked = {}, same = 0
  names.forEach(function(n) { picked[n] = 0 })
  answers.forEach(function(side, i) { if (side) picked[plan[i][side]]++; else same++ })
  var ranks = names.map(function(n) { return { name: n, picked: picked[n], met: answers.length } })
    .sort(function(x, y) { return y.picked - x.picked })
  var n = answers.length - same, most = ranks[0].picked, luck = 0
  // The chance of either preset being picked this often by tossing a coin.
  for (var k = most; k <= n; k++) {
    var ways = 1
    for (var i = 1; i <= k; i++) ways = ways * (n - k + i) / i
    luck += 2 * ways / Math.pow(2, n)
  }
  var sure = most === ranks[1].picked || luck >= 0.2 ? (n ? "none" : "alike") : luck < 0.05 ? "clear" : "lean"
  if (n && same > answers.length / 2) sure = "rare"
  if (answers.length < rounds && sure !== "clear" && sure !== "lean") sure = "few"
  return { ranks: ranks, same: same, sure: sure }
}
