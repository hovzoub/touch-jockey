// Simulate pointer-up before the final animation frame, using the real lane handlers.
const assert = require("node:assert/strict");
const html = require("node:fs").readFileSync("Sources/TouchJockey/Surface/index.html", "utf8");
const handlers = {}, frames = [], messages = [];
const el = {clientWidth: 400}, lanes = {low: {el, v: 0}}, vertical = false, state = null;
let now = 0;
const performance = {now: () => now};
const $ = () => ({addEventListener: (type, fn) => handlers[type] = fn});
const send = msg => messages.push(msg.t);
const renderLane = () => {}, lockScreenAwake = () => {};
const getComputedStyle = () => ({getPropertyValue: () => 0});
const requestAnimationFrame = fn => frames.push(fn);
eval(html.slice(html.indexOf("const pointers = new Map"), html.indexOf("// ---- mixer screen")));
for (const type of ["pointerup", "pointercancel"]) {
    messages.length = 0;
    const e = {pointerId: 1, preventDefault() {}, target: {closest: () => el}, clientX: 0};
    handlers.pointerdown(e);
    now += 12;
    e.clientX = 30;
    handlers.pointermove(e);
    now += 2;
    handlers[type]({...e, type});
    frames.splice(0).forEach(fn => fn());
    assert.deepEqual(messages, type === "pointerup" ?
        ["grab", "lane", "flick", "release"] : ["grab", "release"]);
    now += 500;
}
console.log("ok 05 - no stale lane or cancelled flick");
