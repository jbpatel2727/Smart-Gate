// Live photo capture for the gate. Guard entry requires a real photo taken at
// the moment of entry (section 8 step 5) — not a picked-from-gallery image — so
// this always tries the device camera first via getUserMedia. If that's denied
// or unsupported (some desktop test setups), guard-entry.html falls back to a
// <input type="file" capture="environment"> which still forces the OS camera UI
// on a real phone.

export async function startCamera(videoEl, facingMode = "environment") {
    const stream = await navigator.mediaDevices.getUserMedia({
        video: { facingMode },
        audio: false
    });
    videoEl.srcObject = stream;
    await videoEl.play();
    return stream;
}

export function stopCamera(stream) {
    if (!stream) return;
    stream.getTracks().forEach((track) => track.stop());
}

// Snapshots the current video frame to a JPEG Blob at a size reasonable for a
// gate photo (not full sensor resolution — keeps uploads fast on weak gate wifi).
export function captureFrame(videoEl, maxWidth = 720) {
    const scale = Math.min(1, maxWidth / videoEl.videoWidth);
    const canvas = document.createElement("canvas");
    canvas.width = Math.round(videoEl.videoWidth * scale);
    canvas.height = Math.round(videoEl.videoHeight * scale);
    const ctx = canvas.getContext("2d");
    ctx.drawImage(videoEl, 0, 0, canvas.width, canvas.height);
    return new Promise((resolve) => canvas.toBlob(resolve, "image/jpeg", 0.85));
}
