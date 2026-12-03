let rissaMatch = null;
let rissaBusy = null;
let rissaPoll = 0;
let rissaClock = 0;
let rissaOffset = 0;
let rissaDismissed = null;
let rissaLastTap = 0;
let rissaIntroBuffer;
let rissaIntroSource;
let rissaIntroMatch;

function loadRissaIntro() {
 if (!rissaIntroBuffer) {
  rissaIntroBuffer = fetch('/dj-sounds/rissa.mp3?v=2').then(response => {
   if (!response.ok) throw new Error('Audio Rissa non disponibile.');
   return response.arrayBuffer();
  }).then(data => pmAudio.decodeAudioData(data)).catch(() => {
   rissaIntroBuffer = null;
   return null;
  });
 }
 return rissaIntroBuffer;
}

async function playRissaIntro(match) {
 if (rissaIntroMatch === match.id || pmAudio?.state !== 'running') return;
 rissaIntroMatch = match.id;
 const buffer = await loadRissaIntro();
 if (!buffer || rissaMatch?.id !== match.id || rissaMatch.status !== 'active') return;
 const remaining = (rissaTime(rissaMatch) - 8000) / 1000;
 if (remaining < 0.6) return;
 try {
  const source = pmAudio.createBufferSource();
  const gain = pmAudio.createGain();
  source.buffer = buffer;
  source.playbackRate.value = Math.max(1, buffer.duration / remaining);
  gain.gain.value = 1.00 * mixClubEffect(source);
  source.connect(gain);
  gain.connect(pmAudio.destination);
  source.onended = () => {
   source.disconnect();
   gain.disconnect();
   if (rissaIntroSource === source) rissaIntroSource = null;
  };
  source.start();
  rissaIntroSource = source;
 } catch (error) {
  console.warn('Riproduzione audio Rissa non riuscita.', error);
 }
}

function resetRissa() {
 clearTimeout(rissaPoll);
 clearInterval(rissaClock);
 rissaPoll = setTimeout(pollRissa, 1500);
 rissaClock = 0;
 rissaMatch = null;
 rissaIntroMatch = null;
 rissaIntroSource?.stop();
 rissaIntroSource = null;
 rissaDismissed = null;
 rissaBusy = null;
 el('rissaDialog').close();
}

function rissaTime(match) {
 return Date.parse(match.ends_at) - (Date.now() + rissaOffset);
}

function drawRissaClock() {
 const match = rissaMatch;
 if (match?.status !== 'active') return;
 const remaining = rissaTime(match);
 const beforeStart = remaining > 8000;
 el('rissaTimer').textContent = beforeStart
  ? String(Math.ceil((remaining - 8000) / 1000))
  : (Math.max(0, remaining) / 1000).toFixed(1).replace('.', ',') + ' s';
 el('rissaProgress').value = Math.max(0, Math.min(8000, remaining));
 el('rissaTap').disabled = beforeStart || remaining <= 0;
 el('rissaHint').textContent = beforeStart ? 'Preparati!' :
  remaining > 0 ? 'Tocca più veloce che puoi!' : 'Calcolo del risultato…';
}

function renderRissa(match, requestStarted) {
 const previous = rissaMatch;
 rissaMatch = match;
 clearInterval(rissaClock);
 if (!match || match.status === 'declined' ||
     (match.status === 'pending' && Date.parse(match.expires_at) <= Date.parse(match.server_now))) {
  rissaMatch = null;
  if (previous?.status === 'pending') el('rissaDialog').close();
  return;
 }

 const mine = match.sender === user.id;
 const pending = match.status === 'pending';
 const active = match.status === 'active';
 const result = match.status === 'finished';
 const myHits = mine ? match.sender_hits : match.receiver_hits;
 const otherHits = mine ? match.receiver_hits : match.sender_hits;
 rissaOffset = Date.parse(match.server_now) - (Date.now() + requestStarted) / 2;

 if (active && previous?.status === 'pending') rissaDismissed = null;
 if (rissaDismissed !== match.id && !el('rissaDialog').open) {
  el('personActions').close();
  el('rissaDialog').showModal();
 }
 el('rissaPlay').hidden = pending;
 el('rissaAccept').hidden = !pending || mine;
 el('rissaDecline').hidden = !pending || mine;
 el('rissaClose').hidden = active || (pending && !mine);
 el('rissaName').textContent = match.opponent;
 el('rissaOwnHits').textContent = myHits;
 el('rissaOtherHits').textContent = otherHits;
 el('rissaMessage').textContent = pending
  ? (mine ? 'Aspettiamo che ' + match.opponent + ' accetti.' : match.opponent + ' ti sfida. Ci stai?')
  : result ? (myHits === otherHits ? 'Parità!' : myHits > otherHits ? 'Hai vinto! +25 punti pista' : match.opponent + ' ha vinto!') : '';

 if (pending && pmAudio) void loadRissaIntro();
 if (active) {
  void playRissaIntro(match);
  drawRissaClock();
  rissaClock = setInterval(drawRissaClock, 50);
 } else if (result) {
  el('rissaTimer').textContent = 'Tempo scaduto';
  el('rissaProgress').value = 0;
  el('rissaTap').disabled = true;
  el('rissaHint').textContent = myHits === otherHits
   ? 'Chupito della pace per entrambi!'
   : myHits > otherHits ? 'Offri il chupito della pace!' : 'Ricevi il chupito della pace!';
  void refreshBar(version);
  void refreshChat(version);
 }
 if (active && previous?.status !== 'active') void refreshChat(version);
}

async function rissaAction(action = 'status', receiver = null) {
 if (rissaBusy === 'status' && action !== 'status') {
  setTimeout(() => {
   const pending = action === 'invite'
    ? el('personActions').open && receiver === personTarget
    : el('rissaDialog').open && rissaMatch?.status === 'pending';
   if (pending) void rissaAction(action, receiver);
  }, 100);
  return;
 }
 if (rissaBusy || !db || !activeUserId || !user || !liveSession || el('club').hidden) return;
 const currentVersion = version;
 const requestStarted = Date.now();
 const previous = rissaMatch;
 rissaBusy = action;
 clearTimeout(rissaPoll);
 try {
  const {data, error} = await db.rpc('rissa_gabber', {
   p_action: action,
   p_match: previous?.status === 'finished' ? null : previous?.id ?? null,
   p_receiver: receiver
  });
  if (version !== currentVersion || el('club').hidden) return;
  if (error) throw error;
  if (action === 'invite' && !data) throw new Error('Sfida non disponibile');
  if (data || previous?.status !== 'finished') renderRissa(data, requestStarted);
 } catch (error) {
  if (version !== currentVersion) return;
  if (action !== 'status') {
   const status = action === 'invite' ? 'personActionStatus' : 'rissaMessage';
   el(status).textContent = error.message || 'Sfida non disponibile';
  }
 } finally {
  if (version === currentVersion) {
   rissaBusy = null;
   rissaPoll = setTimeout(pollRissa, ['pending', 'active'].includes(rissaMatch?.status) ? 350 : 1500);
  }
 }
}

function pollRissa() {
 if (!document.hidden && activeUserId && liveSession && !el('club').hidden) {
  void rissaAction();
 } else {
  rissaPoll = setTimeout(pollRissa, 1500);
 }
}

el('personRissa').onclick = () => void rissaAction('invite', personTarget);
el('rissaAccept').onclick = () => void rissaAction('accept');
el('rissaDecline').onclick = () => void rissaAction('decline');
el('rissaClose').onclick = () => {
 rissaDismissed = rissaMatch?.id;
 el('rissaDialog').close();
};
el('rissaDialog').addEventListener('cancel', event => {
 event.preventDefault();
 if (!el('rissaClose').hidden) el('rissaClose').click();
});
el('rissaTap').onclick = () => {
 const match = rissaMatch;
 const now = performance.now();
 if (match?.status !== 'active' || rissaTime(match) > 8000 || rissaTime(match) <= 0 ||
     now - rissaLastTap < 45) return;
 rissaLastTap = now;
 void db.rpc('rissa_gabber', {p_action: 'tap', p_match: match.id}).then(() => {}, () => {});
};
pollRissa();
