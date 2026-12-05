const floorSoundFiles = new Map([['po-po', 'po-po.mp3']]);
const floorSoundBuffers = new Map();
let floorSoundSource = null;

function loadFloorSound(effect) {
 if (!floorSoundBuffers.has(effect)) {
  const buffer = fetch('/dj-sounds/' + floorSoundFiles.get(effect)).then(response => {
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
 if (pmAudio) for (const effect of floorSoundFiles.keys()) loadFloorSound(effect);
}

document.addEventListener('pointerdown', prepareFloorSounds, {passive: true});

async function playFloorSound(event, preview = false) {
 if (!floorSoundFiles.has(event.effect)) return false;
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
  if (!preview && playerReady && youtubePlayer &&
      (!youtubePlayer.getVolume() || youtubePlayer.isMuted())) return false;
  floorSoundSource?.stop();
  const source = pmAudio.createBufferSource();
  const gain = pmAudio.createGain();
  source.buffer = buffer;
  gain.gain.value = 0.90 * mixClubEffect(source, preview);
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
