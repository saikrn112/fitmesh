// Firestore rules tests. Synthetic data only.
// Run from repo root: scripts/test_rules.sh  (starts the emulator via firebase-tools)
import { test, before, after, beforeEach } from 'node:test';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { initializeTestEnvironment, assertFails, assertSucceeds } from '@firebase/rules-unit-testing';
import { doc, getDoc, setDoc, getDocs, collection, serverTimestamp, deleteField, deleteDoc } from 'firebase/firestore';

const rules = readFileSync(fileURLToPath(new URL('../../firestore.rules', import.meta.url)), 'utf8');
// Use whatever admin UID is currently configured in the rules (placeholder or real).
const ADMIN = rules.match(/request\.auth\.uid == '([^']+)'/)[1];
const MOM = 'mom-uid', OTHER = 'other-uid', PENDING = 'pending-uid';

let env;
before(async () => {
  env = await initializeTestEnvironment({ projectId: 'demo-fitmesh', firestore: { rules } });
});
after(async () => { await env?.cleanup(); });
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    await setDoc(doc(db, 'devices', MOM), { enabled: true, metrics: ['steps', 'sleep'], label: 'Synthetic' });
    await setDoc(doc(db, 'devices', OTHER), { enabled: true, metrics: ['steps'], label: 'Synthetic 2' });
    await setDoc(doc(db, 'devices', PENDING), { enabled: false, metrics: ['steps', 'sleep'] });
  });
});

const db = (uid) => (uid ? env.authenticatedContext(uid) : env.unauthenticatedContext()).firestore();
const steps = (date = '2026-01-01') => ({ date, zone: 'UTC', count: 1234, fetchedAt: serverTimestamp() });
const sleep = () => ({ start: '2026-01-01T22:00:00Z', end: '2026-01-02T06:00:00Z', source: 'com.example.synthetic', stages: [{ start: 'a', end: 'b', type: 4 }], fetchedAt: serverTimestamp() });
const SLEEP_ID = 'a'.repeat(64);

test('unauthenticated and unknown UIDs are denied', async () => {
  await assertFails(setDoc(doc(db(null), 'devices', MOM, 'steps', '2026-01-01'), steps()));
  await assertFails(setDoc(doc(db('unknown-uid'), 'devices', 'unknown-uid', 'steps', '2026-01-01'), steps()));
  await assertFails(getDoc(doc(db('unknown-uid'), 'devices', MOM)));
});

test('unapproved device cannot upload health data', async () => {
  await assertFails(setDoc(doc(db(PENDING), 'devices', PENDING, 'steps', '2026-01-01'), steps()));
  await assertFails(setDoc(doc(db(PENDING), 'devices', PENDING, 'sleep', SLEEP_ID), sleep()));
});

test('unapproved device can still write a status heartbeat and error code', async () => {
  await assertSucceeds(setDoc(doc(db(PENDING), 'devices', PENDING, 'status', 'current'),
    { heartbeat: serverTimestamp(), lastError: 'NOT_APPROVED', lastErrorAt: serverTimestamp() }, { merge: true }));
});

test('approved device can write its own permitted records', async () => {
  await assertSucceeds(setDoc(doc(db(MOM), 'devices', MOM, 'steps', '2026-01-01'), steps()));
  await assertSucceeds(setDoc(doc(db(MOM), 'devices', MOM, 'sleep', SLEEP_ID), sleep()));
  await assertSucceeds(setDoc(doc(db(MOM), 'devices', MOM, 'status', 'current'),
    { lastSuccessfulUpload: serverTimestamp(), stepsDocs: 7, sleepDocs: 1, lastError: deleteField(),
      stepsNewestAt: new Date(), sleepNewestAt: new Date(), batteryUnrestricted: true, hibernationExempt: false, notificationsAllowed: true,
      lastRunAt: serverTimestamp(), lastRunResult: 'OK', interruptedCount: 2, lastInterruptedAt: new Date(), standbyBucket: 'RARE' },
    { merge: true }));
});

test('metric not in devices/{uid}.metrics is denied', async () => {
  await assertFails(setDoc(doc(db(OTHER), 'devices', OTHER, 'sleep', SLEEP_ID), sleep()));
});

test('invalid payloads are denied', async () => {
  const ref = (id) => doc(db(MOM), 'devices', MOM, 'steps', id);
  await assertFails(setDoc(ref('2026-01-01'), { ...steps(), extra: 1 }));
  await assertFails(setDoc(ref('2026-01-01'), { ...steps(), count: 'many' }));
  await assertFails(setDoc(ref('2026-01-01'), steps('2026-01-02')));
  await assertFails(setDoc(ref('not-a-date'), steps('not-a-date')));
  await assertFails(setDoc(doc(db(MOM), 'devices', MOM, 'status', 'current'), { stepsValue: 5000 }));
});

test('device cannot write another UID or approve itself', async () => {
  await assertFails(setDoc(doc(db(OTHER), 'devices', MOM, 'steps', '2026-01-01'), steps()));
  await assertFails(setDoc(doc(db(OTHER), 'devices', MOM, 'status', 'current'), { heartbeat: serverTimestamp() }));
  await assertFails(setDoc(doc(db(PENDING), 'devices', PENDING), { enabled: true, metrics: ['steps'] }));
  await assertFails(getDoc(doc(db(OTHER), 'devices', MOM)));
});

test('owner reads own device doc only; cannot read health data or status', async () => {
  await assertSucceeds(getDoc(doc(db(MOM), 'devices', MOM)));
  await assertFails(getDoc(doc(db(MOM), 'devices', MOM, 'steps', '2026-01-01')));
  await assertFails(getDoc(doc(db(MOM), 'devices', MOM, 'status', 'current')));
  await assertFails(getDocs(collection(db(MOM), 'devices')));
});

test('enrollment: owner creates with strict schema; admin lists', async () => {
  await assertSucceeds(setDoc(doc(db(MOM), 'enrollments', MOM), { version: '0.1.0', createdAt: serverTimestamp() }));
  await assertSucceeds(getDoc(doc(db(MOM), 'enrollments', MOM)));
  await assertFails(setDoc(doc(db(OTHER), 'enrollments', OTHER), { version: '0.1.0', createdAt: serverTimestamp(), name: 'x' }));
  await assertFails(setDoc(doc(db(OTHER), 'enrollments', MOM), { version: '0.1.0', createdAt: serverTimestamp() }));
  await assertFails(getDocs(collection(db(MOM), 'enrollments')));
  await assertSucceeds(getDocs(collection(db(ADMIN), 'enrollments')));
});

test('checklist: admin writes plan, owner reads it; owner writes own ticks only', async () => {
  const plan = { items: [{ id: 'abc', kind: 'medicine', name: 'Synthetic', detail: '', times: ['08:00'] }], updatedAt: new Date() };
  await assertSucceeds(setDoc(doc(db(ADMIN), 'devices', MOM, 'plan', 'current'), plan));
  await assertFails(setDoc(doc(db(MOM), 'devices', MOM, 'plan', 'current'), plan));
  await assertSucceeds(getDoc(doc(db(MOM), 'devices', MOM, 'plan', 'current')));
  await assertFails(getDoc(doc(db(OTHER), 'devices', MOM, 'plan', 'current')));
  const ticks = (date) => ({ date, zone: 'UTC', done: { 'abc@08:00': '2026-01-01T08:05:00Z' }, updatedAt: serverTimestamp() });
  await assertSucceeds(setDoc(doc(db(MOM), 'devices', MOM, 'checks', '2026-01-01'), ticks('2026-01-01')));
  await assertFails(setDoc(doc(db(MOM), 'devices', MOM, 'checks', '2026-01-01'), ticks('2026-01-02')));
  await assertFails(setDoc(doc(db(PENDING), 'devices', PENDING, 'checks', '2026-01-01'), ticks('2026-01-01')));
  await assertFails(setDoc(doc(db(OTHER), 'devices', MOM, 'checks', '2026-01-01'), ticks('2026-01-01')));
  await assertFails(getDoc(doc(db(MOM), 'devices', MOM, 'checks', '2026-01-01')));
});

test('bloodwork: only the admin reads, writes and deletes it', async () => {
  const lab = (date) => ({ date, lab: 'Synthetic Lab', source: 'synthetic.pdf', sex: 'female', updatedAt: new Date(),
    results: [{ id: 'hb', name: 'Haemoglobin', group: 'Blood count', unit: 'g/dL', value: 13.5, low: 12, high: 15 }] });
  const ref = (uid, date = '2026-01-01') => doc(db(uid), 'devices', MOM, 'labs', date);
  await assertSucceeds(setDoc(ref(ADMIN), lab('2026-01-01')));
  await assertSucceeds(getDocs(collection(db(ADMIN), 'devices', MOM, 'labs')));
  for (const uid of [MOM, OTHER, null]) {
    await assertFails(getDoc(ref(uid)));
    await assertFails(setDoc(ref(uid), lab('2026-01-01')));
    await assertFails(deleteDoc(ref(uid)));
  }
  await assertFails(setDoc(ref(ADMIN), lab('2026-01-02')));
  await assertFails(setDoc(ref(ADMIN, 'latest'), lab('latest')));
  await assertFails(setDoc(ref(ADMIN), { ...lab('2026-01-01'), extra: 1 }));
  await assertFails(setDoc(ref(ADMIN), { ...lab('2026-01-01'), results: [] }));
  await assertSucceeds(deleteDoc(ref(ADMIN)));
});

test('admin can read health data, status and approve devices', async () => {
  await env.withSecurityRulesDisabled(async (ctx) => {
    await setDoc(doc(ctx.firestore(), 'devices', MOM, 'steps', '2026-01-01'), { date: '2026-01-01', zone: 'UTC', count: 1, fetchedAt: new Date() });
  });
  await assertSucceeds(getDoc(doc(db(ADMIN), 'devices', MOM, 'steps', '2026-01-01')));
  await assertSucceeds(getDocs(collection(db(ADMIN), 'devices', MOM, 'steps')));
  await assertSucceeds(getDoc(doc(db(ADMIN), 'devices', MOM, 'status', 'current')));
  await assertSucceeds(getDocs(collection(db(ADMIN), 'devices')));
  await assertSucceeds(setDoc(doc(db(ADMIN), 'devices', PENDING), { enabled: true, metrics: ['steps'], label: 'Synthetic' }));
});
