const floorSoundNames = ['sirena', 'adriatika', 'su-le-mani', 'rave', 'rissa'];
const floorSoundVersions = {sirena: 2, rissa: 2};
const floorSoundBuffers = new Map();
let floorSoundPending = false;
let floorSoundSource = null;

function loadFloorSound(effect) {
 if (!floorSoundBuffers.has(effect)) {
  const audioVersion = floorSoundVersions[effect];
  const audioUrl = '/dj-sounds/' + effect + '.mp3' + (audioVersion ? '?v=' + audioVersion : '');
  const buffer = fetch(audioUrl).then(response => {
   if (!response.ok) throw new Error('Audio non disponibile.');
   return response.arrayBuffer();
  }).then(data => pmAudio.decodeAudioData(data)).catch(() => {
   floorSoundBuffers.delete(effect);
   return null;
  });
  floorSoundBuffers.set(effect, buffer);
 }
 return floorSoundBuffers.get(effect);
}

function prepareFloorSounds() {
 if (!user) return;
 void resumeClubAudio().catch(() => {});
 if (pmAudio) floorSoundNames.forEach(loadFloorSound);
}

document.addEventListener('pointerdown', prepareFloorSounds, {passive: true});

async function playFloorSound(event, preview = false) {
 if (!floorSoundNames.includes(event.effect)) return false;
 const currentVersion = version;
 const fresh = () => currentVersion === version && user && (preview
  ? admin && clubDoorOpen !== true
  : String(liveSession) === String(event.session_id) && clubDoorOpen === true &&
    !personallyPaused && !audioBlocked);
 if (!fresh()) return false;
 const started = Date.now();
 if (preview) await resumeClubAudio();
 if (pmAudio?.state !== 'running') return false;
 const buffer = await loadFloorSound(event.effect);
 if (!buffer || (!preview && Date.now() - started > 1200) || !fresh()) return false;
 try {
  const volume = !preview && playerReady && youtubePlayer ? youtubePlayer.getVolume() / 100 : 1;
  if (!volume || (!preview && playerReady && youtubePlayer?.isMuted())) return false;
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
  return true;
 } catch {
  return false;
 }
}

el('djSoundPads').addEventListener('click', async event => {
 const button = event.target.closest('button[data-sound]');
 if (!button || !admin || floorSoundPending) return;
 const status = el('djSoundStatus');
 floorSoundPending = true;
 const currentVersion = version;
 try {
  if (clubDoorOpen !== true) {
   const played = await playFloorSound({effect: button.dataset.sound}, true);
   if (currentVersion === version) {
    status.textContent = played ? 'Anteprima DJ · ' + button.textContent.trim()
     : 'Impossibile riprodurre l’anteprima. Riprova.';
   }
   return;
  }
  if (!liveSession) {
   status.textContent = 'La pista si sta sincronizzando. Riprova tra poco.';
   return;
  }
  prepareFloorSounds();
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
