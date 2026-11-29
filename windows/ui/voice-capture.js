// Audio worklet that forwards the microphone's mono samples to the page while a voice marker records.
class VoiceCapture extends AudioWorkletProcessor {
  process(inputs) {
    const channel = inputs[0]?.[0];
    if (channel) this.port.postMessage(channel.slice(0));
    return true;
  }
}

registerProcessor('voice-capture', VoiceCapture);
