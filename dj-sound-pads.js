const floorSoundNames = ['sirena', 'adriatika', 'su-le-mani', 'rave', 'rissa'];
const floorSoundBuffers = new Map();
let floorSoundPending = false;
let floorSoundSource = null;

async function prepareFloorSounds() {
 if (!pmAudio || !user) return;
 try {
  await pmAudio.resume();
 } catch {
  return;
 }
 for (const effect of floorSoundNames) {
  if (floorSoundBuffers.has(effect)) continue;
  const buffer = fetch('/dj-sounds/' + effect + '.mp3').then(response => {
   if (!response.ok) throw new Error('Audio non disponibile.');
   return response.arrayBuffer();
  }).then(data => pmAudio.decodeAudioData(data)).catch(() => {
   floorSoundBuffers.delete(effect);
   return null;
  });
  floorSoundBuffers.set(effect, buffer);
 }
}

document.addEventListener('pointerdown', prepareFloorSounds, {passive: true});

async function playFloorSound(event) {
 if (pmAudio?.state !== 'running' || !floorSoundNames.includes(event.effect)) return;
 const currentVersion = version;
 const fresh = () => currentVersion === version && user && liveSession === event.session_id &&
  clubDoorOpen === true && !personallyPaused && !audioBlocked;
 if (!fresh()) return;
 let stillFresh = true;
 const expiration = setTimeout(() => { stillFresh = false; }, 1200);
 const buffer = await floorSoundBuffers.get(event.effect);
 clearTimeout(expiration);
 if (!buffer || !stillFresh || !fresh()) return;
 try {
  const volume = playerReady && youtubePlayer ? youtubePlayer.getVolume() / 100 : 1;
  if (!volume || (playerReady && youtubePlayer?.isMuted())) return;
  floorSoundSource?.stop();
  const source = pmAudio.createBufferSource();
  const gain = pmAudio.createGain();
  source.buffer = buffer;
  gain.gain.value = 0.43 * volume;
  source.connect(gain);
  gain.connect(pmAudio.destination);
  floorSoundSource = source;
  source.onended = () => {
   source.disconnect();
   gain.disconnect();
   if (floorSoundSource === source) floorSoundSource = null;
  };
  source.start();
 } catch {
  // A mobile browser can suspend audio when the app moves into the background.
 }
}

el('djSoundPads').addEventListener('click', async event => {
 const button = event.target.closest('button[data-sound]');
 if (!button || !admin || floorSoundPending) return;
 const status = el('djSoundStatus');
 if (!liveSession || clubDoorOpen !== true) {
  status.textContent = 'Apri la pista per lanciare gli effetti.';
  return;
 }
 void prepareFloorSounds();
 floorSoundPending = true;
 const currentVersion = version;
 try {
  const {error} = await db.rpc('play_dj_sound', {
   p_session: liveSession,
   p_effect: button.dataset.sound
  });
  if (error) throw error;
  if (currentVersion === version) status.textContent = button.textContent.trim() + ' lanciato in pista.';
 } catch (error) {
  if (currentVersion === version) status.textContent = error.message || 'Impossibile lanciare il suono.';
 } finally {
  floorSoundPending = false;
 }
});
