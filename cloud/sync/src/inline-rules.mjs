import data from "./inline-data.json" with {type:"json"};

const {economy, construction, core, cities, cells, capital} = data;
export const compactRulesVersion = "weekly1/economy8/construction2/" + data.map;
const neighbors = new Map(cells.map(([id, around]) => [id, around]));
const cityInfo = new Map(cities.map(([id, cell, rank]) => [id, {cell, rank:construction.ranks.indexOf(rank)+1}]));
const resources = ["gold","provisions","power","logistics"];
const groupPlan = {back:12,chest:12,legs:13,shoulders:6,biceps:4,triceps:5,abs:6};
const vector = fn => Object.fromEntries(resources.map(key => [key,fn(key)]));
const mean = values => values.reduce((sum,x) => sum+x,0) / (values.length || 1);
const floor = x => Math.abs(x - Math.round(x)) <= 1e-9 ? Math.round(x) : Math.floor(x);
const score = x => Number.isInteger(x) && x >= -10000 && x <= 10000;
const owns = (owned,id) => owned.has(cityInfo.get(id)?.cell);
const fortressAt = new Map(cities.map(([id,cell]) => [cell,id]));
const forts = cells => cities.filter(([,cell]) => cells.includes(cell)).map(([id]) => id);
const same = (a,b) => {
  if (a === b) return true;
  if (typeof a === "number" && typeof b === "number") return !Number.isInteger(a) && !Number.isInteger(b) && Math.abs(a-b) <= 1e-12;
  if (a === null || b === null || typeof a !== "object" || typeof b !== "object") return false;
  const keys = Object.keys(a);
  return Array.isArray(a) === Array.isArray(b) && keys.length === Object.keys(b).length &&
    keys.every(key => Object.hasOwn(b,key) && same(a[key],b[key]));
};
const day = value => new Date(value * 86400000).toISOString().slice(0,10);

function requireRule(condition, code) { if (!condition) throw new Error(code); }

function connected(owned) {
  if (!owned.has(capital)) return false;
  const seen = new Set([capital]);
  for (const id of seen) {
    for (const near of neighbors.get(id)) if (owned.has(near)) seen.add(near);
  }
  return seen.size === owned.size;
}

// A compact trusted parent projection. The HTTP checkpoint verifier still checks the complete v6 and journal.
export function project(doc) {
  const s = doc.campaign, w = doc.weekly.snapshot;
  requireRule(doc.save_version === 6 && s.map_version === data.map && s.economy.active_version === 8 &&
    s.construction.catalog_version === 2 && w.weekly_version === 1, "unsupported_version");
  const order = new Set();
  for (const row of s.history) {
    if (row.kind === "captured") for (const id of row.cells) order.add(id);
    if (row.kind === "retreated") for (const id of row.cells) order.delete(id);
  }
  return {holdings:s.holdings, lost:s.lost, ever:s.ever_owned, order:[...order], historical:s.historical_max,
    first:s.fortress_records, resources:s.resources, warehouse:s.balance.warehouse, wall:s.balance.wall_remainder,
    buildings:s.construction.buildings, gameDay:s.economy.day, convoy:s.economy.convoy_week,
    revision:Object.keys(s.operation_ids).length, lastWeek:w.last_week, firstDay:w.first_day,
    originalDay:w.original_game_day, limits:w.limits, flex:w.flex, freeze:w.freeze,
    evaluated:w.evaluated, status:w.reports.at(-1)?.status ?? null};
}

function effects(s, owned) {
  const sum = {discount:0,gold:0,provisions:0,logistics:0,defense:0,convoy_bonus:0};
  for (const {city,type,level} of Object.values(s.buildings)) {
    if (!owns(owned,city)) continue;
    const spec = construction.buildings[type], key = spec.effect, value = spec.levels[level-1];
    if (key === "defense") sum[key] = Math.max(sum[key],value);
    else if (key !== "palace") sum[key] += value;
  }
  for (const [city,specialty] of Object.entries(construction.specialties)) {
    if (owns(owned,city)) sum.discount += specialty.discount;
  }
  sum.convoy_bonus = sum.logistics;
  for (const key of Object.keys(sum)) sum[key] = Math.min(sum[key],construction.caps[key]);
  return sum;
}

function assessment(rating, start, flex) {
  const {days,t_bp:train,valid_sets:sets,cardio_credited:cardio,nutrition_threshold_exceeded:threshold} = rating;
  requireRule(Array.isArray(days) && days.length === 7 && score(train) && typeof cardio === "boolean" &&
    typeof threshold === "boolean" && sets && Object.keys(sets).length === 7, "assessment");
  let counted = 0;
  for (const [key,limit] of Object.entries(groupPlan)) {
    requireRule(Number.isInteger(sets[key]) && sets[key] >= 0 && sets[key] <= 10000,"assessment");
    counted += Math.min(sets[key],limit);
  }
  const scores = [], T = train / 10000;
  let D = Math.max(0,-T), bad = threshold;
  let last_flex_day = -1;
  const nutrition_days = days.map((row,index) => {
    const current = start + index;
    requireRule(row.date === day(current) && ["ordinary","flex_neutral","flex_rated"].includes(row.mode),"assessment");
    const used = row.mode !== "ordinary";
    if (used) {
      requireRule(current >= flex.next_day,"flex_limit");
      flex.next_day = current+10;
      flex.last_day = last_flex_day = current;
    }
    const neutral = row.mode === "flex_neutral";
    let value = null;
    if (!neutral) {
      requireRule(score(row.s_bp) && (!used || row.s_bp < 0),"assessment");
      value = row.s_bp / 10000;
      scores.push(value);
      D += Math.max(0,-value);
      bad ||= value < 0;
    }
    return {date:row.date,calories:null,protein_g:null,flex:used,score:value};
  });
  const N = mean(scores);
  return {N,T,Q:(N+T)*0.5,D,bad,nutrition_days,weekly_calories:null,evaluated_days:scores.length,
    validated_sets:sets,volume:counted/58,cardio,next_flex_day:flex.next_day,last_flex_day};
}

export function recompute(parent, intent, event, operationId) {
  const s = structuredClone(parent);
  const owned = new Set(s.holdings), order = new Set(s.order), rows = [];
  requireRule(owned.size === s.holdings.length && core.every(id => owned.has(id)) && connected(owned),"invalid_parent");
  const cap = key => economy.caps[key] + s.warehouse[key];
  function post(kind, amounts, pricing) {
    const overflow = vector(() => 0);
    const delta = vector(key => {
      const amount = amounts[key] ?? 0;
      const actual = amount > 0 ? Math.min(amount,Math.max(0,cap(key)-s.resources[key])) : amount;
      overflow[key] = amount-actual;
      s.resources[key] += actual;
      requireRule(s.resources[key] >= 0,"funds");
      return actual;
    });
    rows.push({kind,delta,balance:{...s.resources},overflow,...(pricing ? {pricing} : {})});
  }
  const report = {};
  const action = {};
  const operations = [];
  function lose(count,cause) {
    const result = [];
    for (let i=0; i<count; i++) {
      const choice = [...order].reverse().find(id => {
        if (core.includes(id) || !owned.delete(id)) return false;
        if (connected(owned)) return true;
        owned.add(id);
        return false;
      });
      requireRule(choice,"connected_loss");
      order.delete(choice);
      s.lost.push(choice);
      result.push(choice);
      s.wall = 0;
    }
    // Godot emits fortress IDs in map order separately for each retreat batch.
    for (let i=0; i<result.length; i+=5) {
      operations.push(["__weekly_"+s.lastWeek+"_"+cause+"_"+i,++s.revision]);
      report.lost_fortresses.push(...forts(result.slice(i,i+5)));
    }
    report.lost_cells.push(...result);
  }
  if (intent.kind === "week_close") {
    const start = s.firstDay+s.lastWeek*7;
    requireRule(event?.week_start === day(start) && event.event_id === operationId && ["rated","frozen"].includes(event.status),"calendar");
    s.lastWeek++;
    s.gameDay = s.originalDay+s.lastWeek*7;
    s.status = event.status === "rated" ? "active" : "frozen";
    Object.assign(action,{synthetic:true,source_event:operationId,monday:event.week_start,status:s.status});
    const year = Number(event.week_start.slice(0,4));
    if (s.freeze.year !== year) Object.assign(s.freeze,{year,used:0});
    s.limits.remaining = 0;
    Object.assign(report,{R:mean(s.evaluated),assessment:{},lost_cells:[],lost_fortresses:[],
      losses_by_cause:{damage:0,excess:0},quota_granted:0});
    if (s.status === "frozen") {
      requireRule(s.freeze.used < 6 && s.freeze.consecutive < 2,"freeze_limit");
      s.freeze.used++;
      s.freeze.consecutive++;
    } else {
      s.freeze.consecutive = 0;
      const a = assessment(event.rating,start,s.flex);
      report.assessment = a;
      Object.assign(action,{training_score:a.T,validated_sets:a.validated_sets,cardio:a.cardio,
        nutrition_threshold_exceeded:event.rating.nutrition_threshold_exceeded,
        days:a.nutrition_days.map(entry => ({flex:entry.flex,neutral:entry.score === null,
          ...(entry.score === null ? {} : {score:entry.score})}))});
      s.evaluated = [...s.evaluated,a.Q].slice(-12);
      report.R = mean(s.evaluated);
      const ratio = Math.max(0, Math.min(1, report.R / 0.90));
      s.limits.hold = floor(5+(cells.length-5)*ratio*ratio);
      const scaled = (kind,key,multiplier) => post(kind,vector(r => floor(economy[key][r]*multiplier)));
      const good = a.nutrition_days.filter(d => d.score > 0);
      for (const entry of good) scaled("weekly_nutrition","nutrition_daily",entry.score);
      if (a.T > 0) scaled("weekly_strength","strength_weekly",a.T);
      if (a.cardio) post("weekly_cardio",economy.cardio_weekly);
      const retained = Math.max(.5,1-.10*a.D);
      post("weekly_damage", Object.fromEntries(resources.slice(0,3).map(k => [k,floor(s.resources[k]*retained)-s.resources[k]])));
      const peripheral = owned.size-5;
      const damage = Math.min(floor(.12*a.D*peripheral+.5),Math.floor(peripheral/2));
      lose(damage,"damage");
      const excess = Math.ceil(Math.max(0,owned.size-s.limits.hold)/2);
      lose(excess,"excess");
      report.losses_by_cause = {damage,excess};
      post("weekly_passive",economy.passive_weekly);
      const bonus = effects(s,owned);
      post("weekly_buildings",{gold:bonus.gold,provisions:bonus.provisions,logistics:bonus.logistics});
      if (a.T > 0 || a.cardio || good.length) {
        for (const id of forts([...owned])) post("weekly_fortress:"+id,economy.fortresses[id].weekly);
      }
      s.limits.remaining = report.quota_granted = a.bad ? 0 : floor(20*Math.max(0,Math.min(a.N,a.T)));
    }
  } else {
    requireRule(s.status === "active","week_required");
    const bonus = effects(s,owned);
    switch (intent.kind) {
      case "capture": {
        const {quantity,use_logistics:logistics} = intent;
        requireRule(Number.isInteger(quantity) && quantity >= 1 && quantity <= 5 && typeof logistics === "boolean","quantity");
        requireRule(quantity <= Math.min(s.limits.remaining,s.limits.hold-owned.size),"weekly_limit");
        const acquired = [];
        for (let i=0; i<quantity; i++) {
          const next = cells.find(([id,near,claimable]) => claimable && !owned.has(id) && near.some(x => owned.has(x)))?.[0];
          if (!next) break;
          acquired.push(next);
          owned.add(next);
          order.add(next);
          if (!s.ever.includes(next)) s.ever.push(next);
          s.lost = s.lost.filter(id => id !== next);
        }
        requireRule(acquired.length,"adjacency");
        Object.assign(action,{cells:acquired,revision:s.revision,quantity,use_logistics:logistics});
        const config = economy.capture, n = acquired.length;
        const limit = Math.min(config.power-1,construction.caps.discount);
        const standing = Math.min(limit,bonus.discount), discount = Math.min(config.discount,limit-standing);
        const discounted = logistics ? Math.min(n,Math.floor(s.resources.logistics/config.logistics_per_cell)) : 0;
        const price = {power:n*(config.power-standing)-discounted*discount,
          logistics:discount > 0 ? discounted*config.logistics_per_cell : 0, provisions:n*config.provisions,
          gold:n*config.gold,base:n*config.power,standing_discount:n*standing,logistics_discount:discounted*discount,limit};
        post("capture",vector(key => -price[key]),price);
        report.returned_fortresses = forts(acquired).filter(id => Object.hasOwn(s.first,id));
        for (const cell of acquired) {
          const id = fortressAt.get(cell);
          if (!id || Object.hasOwn(s.first,id)) continue;
          s.first[id] = {first_control:operationId+":fortress_captured",reward_keys:["first:"+id]};
          post("fortress_first",economy.fortresses[id].first);
        }
        s.historical = Math.max(s.historical,owned.size);
        s.limits.remaining -= n;
        break;
      }
      case "construction": {
        const {city_id:city,building:type,target_level:level} = intent;
        requireRule(cityInfo.has(city) && Object.hasOwn(construction.buildings,type),"input");
        requireRule(owns(owned,city),"ownership");
        const spec = construction.buildings[type], key = city+"/"+type;
        const record = s.buildings[key] ?? {city,type,level:0,history:[]};
        const palace = s.buildings[construction.capital+"/palace"]?.level ?? 0;
        requireRule(cityInfo.get(city).rank >= spec.rank && (type !== "palace" || city === construction.capital),"placement");
        requireRule(record.level < spec.levels.length && level === record.level+1,"level");
        requireRule(type === "palace" || level === 1 || palace >= level,"palace");
        Object.assign(action,{revision:s.revision,city,building:type,target_level:level});
        s.buildings[key] = {...record,level,history:[...record.history,operationId]};
        if (type === "palace") s.warehouse = vector(r => construction.warehouses[r][level]);
        post("construction",{gold:-spec.gold[level-1],provisions:-economy.building_provisions[level-1]});
        break;
      }
      case "convoy": {
        const week = Math.floor((Math.max(1,s.gameDay)-1)/7)+1;
        const supplies = {...economy.convoy,logistics:economy.convoy.logistics+bonus.convoy_bonus};
        requireRule(s.convoy !== week,"period");
        requireRule(s.resources.logistics+supplies.logistics <= cap("logistics"),"limit");
        s.convoy = week;
        post("convoy",supplies);
        break;
      }
      default: throw Error("unsupported_operation");
    }
  }
  s.holdings = [...owned].sort();
  s.ever.sort();
  s.lost.sort();
  s.order = [...order];
  operations.push([operationId,++s.revision]);
  return {state:s,rows,report,action,operations};
}

export function checkTransition({previous,candidate,proposal,event}) {
  const action = candidate.weekly.actions.at(-1);
  if (Object.hasOwn(previous.campaign.operation_ids,proposal.operation_id)) throw Error("duplicate");
  const expected = recompute(project(previous),proposal.intent,event,proposal.operation_id);
  requireRule(same(expected.state,project(candidate)),"state_mismatch");
  requireRule(candidate.weekly.actions.length === previous.weekly.actions.length+1 &&
    action?.id === proposal.operation_id && action.kind === proposal.intent.kind && action.week === expected.state.lastWeek &&
    Object.entries(expected.action).every(([key,value]) => same(action[key],value)),"action_mismatch");
  requireRule(expected.operations.every(([id,revision]) =>
    !Object.hasOwn(previous.campaign.operation_ids,id) && candidate.campaign.operation_ids[id] === revision),"operation_mismatch");
  const added = candidate.campaign.economy.ledger.slice(previous.campaign.economy.ledger.length);
  requireRule(same(expected.rows,added.map(({kind,delta,balance,overflow,pricing}) =>
    ({kind,delta,balance,overflow,...(pricing ? {pricing} : {})}))),"ledger_mismatch");
  const actualReport = candidate.weekly.snapshot.reports.at(-1);
  const end = {territories:expected.state.holdings.length,fortresses:forts(expected.state.holdings),resources:expected.state.resources};
  const close = proposal.intent.kind === "week_close";
  const priorReport = close ? null : previous.weekly.snapshot.reports.at(-1);
  const previousTotal = (field,key) => priorReport?.[field][key] ?? 0;
  requireRule(same(actualReport.end,end) && actualReport.K === expected.state.limits.hold &&
    actualReport.quota_remaining === expected.state.limits.remaining,"report_mismatch");
  for (const [field,read] of [["earned",(row,k)=>Math.max(0,row.delta[k])],
    ["spent",(row,k)=>Math.max(0,-row.delta[k])],["overflow",(row,k)=>row.overflow[k]]]) {
    requireRule(same(actualReport[field],vector(k => expected.rows.reduce((sum,row)=>sum+read(row,k),
      previousTotal(field,k)))),"report_mismatch");
  }
  if (close) {
    requireRule(Object.entries(expected.report).every(([key,value]) => same(value,actualReport[key])),"report_mismatch");
  } else if (proposal.intent.kind === "capture") {
    requireRule(same(actualReport.acquired_cells,[...priorReport.acquired_cells,...expected.action.cells]) &&
      same(actualReport.returned_fortresses,[...priorReport.returned_fortresses,...expected.report.returned_fortresses]),"report_mismatch");
  }
  return true;
}

// The starting position is derived exclusively from the game assets.
export function initialPosition(firstDay, worldId) {
  requireRule(Number.isSafeInteger(firstDay),"calendar");
  return {holdings:[...core],lost:[],ever:[...core],order:[],historical:core.length,
    first:{[construction.capital]:{first_control:worldId+":founded",reward_keys:[]}},
    resources:{...economy.opening},warehouse:vector(key => construction.warehouses[key][0]),wall:0,
    buildings:{},gameDay:0,convoy:0,revision:0,lastWeek:0,firstDay,originalDay:0,
    limits:{hold:core.length,remaining:0},flex:{last_day:-1,next_day:firstDay},
    freeze:{year:0,used:0,consecutive:0},evaluated:[],status:null};
}
