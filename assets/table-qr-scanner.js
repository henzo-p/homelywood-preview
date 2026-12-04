(() => {
  window.hwStartTableQrScanner = function (video, onCode, onError) {
    let stream, timer, stopped = false, reading = false, detector;
    let canvas, context;
    try {
      if (typeof BarcodeDetector === "function") detector = new BarcodeDetector({formats:["qr_code"]});
    } catch {}
    const stop = () => {
      stopped = true;
      clearInterval(timer);
      stream?.getTracks().forEach(track => track.stop());
      video.srcObject = null;
    };
    async function read() {
      if (stopped || reading || video.readyState < 2 || !video.videoWidth) return;
      reading = true;
      try {
        let value;
        if (detector) {
          try { value = (await detector.detect(video))[0]?.rawValue; }
          catch { detector = null; }
        }
        if (!detector && typeof window.jsQR === "function") {
          canvas ??= document.createElement("canvas");
          context ??= canvas.getContext("2d", {willReadFrequently:true});
          const scale = Math.min(1, 960 / Math.max(video.videoWidth, video.videoHeight));
          const width = Math.round(video.videoWidth * scale);
          const height = Math.round(video.videoHeight * scale);
          if (canvas.width !== width || canvas.height !== height) {
            canvas.width = width;
            canvas.height = height;
          }
          context.drawImage(video, 0, 0, width, height);
          const frame = context.getImageData(0, 0, width, height);
          value = window.jsQR(frame.data, width, height, {inversionAttempts:"attemptBoth"})?.data;
        }
        if (value && !stopped) await onCode(value);
      } catch {
        if (!stopped) { stop(); onError(); }
      } finally {
        reading = false;
      }
    }
    (async () => {
      try {
        if (!navigator.mediaDevices?.getUserMedia || (!detector && typeof window.jsQR !== "function")) throw Error("Camera unavailable");
        const acquired = await navigator.mediaDevices.getUserMedia({video:{facingMode:{ideal:"environment"}},audio:false});
        if (stopped) {
          acquired.getTracks().forEach(track => track.stop());
          return;
        }
        stream = acquired;
        video.srcObject = stream;
        await video.play();
        if (!stopped) timer = setInterval(read, 260);
      } catch {
        if (!stopped) { stop(); onError(); }
      }
    })();
    return stop;
  };
})();
