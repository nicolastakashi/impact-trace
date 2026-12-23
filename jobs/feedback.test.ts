import { Database } from "bun:sqlite";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { expect, test } from "bun:test";
import { migrate } from "../core/db";
import { CATEGORIES, clip, fit, isoWeek, pendingMondays, verify } from "./feedback";

test("feedback keeps only quotes found in your messages and counts markers itself", () => {
  const db = new Database(":memory:", { strict: true });
  migrate(db);
  const insertMessage = db.query(
    "INSERT INTO events (id, source, kind, week, occurred_at, title, payload, run_id) VALUES (?, 'slack', 'slack_message', ?, ?, '#dev', ?, 'r')",
  );
  insertMessage.run(
    "slack:C/1",
    "2026-W41",
    "2026-10-06T10:00:00Z",
    JSON.stringify({ text: "I'm shipping it Friday, any objection?" }),
  );
  insertMessage.run(
    "slack:C/2",
    "2026-W42",
    "2026-10-13T10:00:00Z",
    JSON.stringify({ text: "Moving the gate today,  any objection?" }),
  );
  insertMessage.run(
    "slack:C/3",
    "2026-W42",
    "2026-10-14T10:00:00Z",
    JSON.stringify({ text: "wdyt? Also, this is unobjectionable" }),
  );
  const verified = verify(db, "2026-W42", {
    patterns: [
      {
        category: "permission",
        why: "",
        markers: ["Any objection", "wdyt"],
        evidence: [
          { quote: "Moving the gate today, any objection?", instead: "" },
          { quote: "shipping it Friday", instead: "" },
        ],
      },
      // A made-up quote is dropped, and a pattern left with one quote goes with it.
      // A category outside the catalog is dropped, even with real quotes.
      {
        category: "smaller-asks",
        why: "",
        markers: ["any objection"],
        evidence: [
          { quote: "Moving the gate today, any objection?", instead: "" },
          { quote: "shipping it Friday", instead: "" },
        ],
      },
      {
        category: "fact-hedge",
        why: "",
        markers: ["sorry"],
        evidence: [
          { quote: "sorry to bother you all", instead: "" },
          { quote: "wdyt? Also", instead: "" },
        ],
      },
    ],
    strength: { category: "intent", why: "", evidence: [{ quote: "never said this at all" }] },
    experiment: { pattern: "permission", do: "Say what you will do." },
  });
  expect(verified.patterns.map((pattern: any) => pattern.name)).toEqual([
    "Asking permission on what you own",
  ]);
  expect(verified.experiment?.pattern).toBe("Asking permission on what you own");
  // Whitespace differences still match; "unobjectionable" does not count as "objection".
  expect(verified.patterns[0].evidence.map((evidence: any) => evidence.week)).toEqual([
    "2026-W42",
    "2026-W41",
  ]);
  expect(verified.patterns[0].trend).toEqual([1, 2]);
  // The one counted message without a quote is listed, so 3 counted = 2 quotes + 1 match.
  expect(verified.patterns[0].matches.map((match: any) => match.text)).toEqual([
    "wdyt? Also, this is unobjectionable",
  ]);
  expect(verified.experiment?.trend).toEqual([1, 2]);
  expect(verified.strength).toBeNull();
  expect(verified.dropped).toBe(4);
});

test("pending lists every ended week without feedback, so a missed Monday is closed later", () => {
  const tuesday = new Date(2026, 9, 27); // Tuesday of W44
  expect(isoWeek(new Date(2026, 9, 19))).toBe("2026-W43");
  expect(isoWeek(new Date(2027, 0, 1))).toBe("2026-W53");
  // Monday slept through: Tuesday closes W43.
  expect(pendingMondays(tuesday, ["2026-W42"])).toEqual(["2026-10-19"]);
  expect(pendingMondays(tuesday, ["2026-W42", "2026-W43"])).toEqual([]);
  // Two weeks off: both close, oldest first.
  expect(pendingMondays(new Date(2026, 10, 9), ["2026-W43"])).toEqual(["2026-10-26", "2026-11-02"]);
  // W44 failed, W45 went fine: W44 is still pending.
  expect(pendingMondays(new Date(2026, 10, 10), ["2026-W43", "2026-W45"])).toEqual(["2026-10-26"]);
  // No feedback yet: only last week.
  expect(pendingMondays(tuesday, [])).toEqual(["2026-10-19"]);
  // Across New Year, and never more than 8 weeks back.
  expect(pendingMondays(new Date(2027, 0, 5), ["2026-W52"])).toEqual(["2026-12-28"]);
  expect(pendingMondays(new Date(2027, 0, 5), ["2025-W01"])).toHaveLength(8);
});

test("every category has a source to show", () => {
  expect(new Set(CATEGORIES.map((category) => category.id)).size).toBe(CATEGORIES.length);
  for (const category of CATEGORIES) {
    expect(["pattern", "strength"]).toContain(category.kind);
    expect(category.refs.length).toBeGreaterThan(0);
    for (const reference of category.refs) {
      expect(reference.url).toMatch(/^https:\/\//);
      expect(reference.q ?? reference.says).toBeTruthy();
      expect(reference.who).toBeTruthy();
    }
  }
});

test("named credit keeps real quotes from this week, once per message", () => {
  const db = new Database(":memory:", { strict: true });
  migrate(db);
  const insertMessage = db.query(
    "INSERT INTO events (id, source, kind, week, occurred_at, title, payload, run_id) VALUES (?, 'slack', 'slack_message', ?, ?, ?, ?, 'r')",
  );
  insertMessage.run(
    "slack:D/1",
    "2026-W43",
    "2026-10-20T10:00:00Z",
    "DM with Jose",
    JSON.stringify({ text: "Great job on this man" }),
  );
  insertMessage.run(
    "slack:C/2",
    "2026-W44",
    "2026-10-27T10:00:00Z",
    "#dev",
    JSON.stringify({ text: "<@U1|nestor> great job, the dashboard is so much faster" }),
  );
  const verified = verify(db, "2026-W44", {
    patterns: [],
    strength: null,
    experiment: { pattern: "", do: "" },
    credit_given: [
      { quote: "nestor> great job", who: "nestor" },
      // The same message twice counts once.
      { quote: "the dashboard is so much faster", who: "nestor" },
      // Last week's credit is in the window, but counts in its own week.
      { quote: "Great job on this man", who: "Jose" },
      { quote: "thanks for all the hard work", who: "Danila" },
    ],
  });
  expect(verified.credit_given.map((credit: any) => [credit.who, credit.week])).toEqual([
    ["nestor", "2026-W44"],
  ]);
});

test("the schema accepts only category ids, so a pattern is never dropped for its name", () => {
  const schema = JSON.parse(
    readFileSync(join(import.meta.dir, "../schemas/feedback.json"), "utf8"),
  );
  const ids = (kind: string) =>
    CATEGORIES.filter((entry) => entry.kind === kind).map((entry) => entry.id);
  expect(schema.properties.patterns.items.properties.category.enum).toEqual(ids("pattern"));
  expect(schema.properties.strength.properties.category.enum).toEqual(ids("strength"));
  expect(schema.properties.experiment.properties.pattern.enum).toEqual(ids("pattern"));
});

test("a long message reaches the model clipped, so 8 weeks fit in its input", () => {
  const pasted = "x".repeat(5000);
  expect(clip(pasted)).toHaveLength(1001);
  expect(clip(pasted).endsWith("…")).toBe(true);
  expect(clip("short stays whole")).toBe("short stays whole");
});

test("when messages pass the budget, the oldest go first and the newest stay", () => {
  const messages = [1, 2, 3, 4].map((order) => ({ order, text: "x".repeat(90) }));
  const size = JSON.stringify(messages[0]).length;
  expect(fit(messages, size * 2).map((message) => message.order)).toEqual([3, 4]);
  expect(fit(messages, size * 4)).toEqual(messages);
});
