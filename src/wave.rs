//! Game haptic WAVs store the left and right actuators in the last two PCM
//! channels. Keep the timing and peak envelope, never play the audio.
pub(crate) struct Wave {
    pub levels: Vec<[f32; 2]>,
    pub duration: f64,
}

pub(crate) fn decode(data: &[u8]) -> Option<Wave> {
    if data.get(..4)? != b"RIFF" || data.get(8..12)? != b"WAVE" {
        return None;
    }
    let mut chunks = data.get(12..)?;
    let mut width = None;
    while chunks.len() >= 8 {
        let len = u32::from_le_bytes(chunks[4..8].try_into().ok()?) as usize;
        let payload = chunks.get(8..8 + len)?;
        match &chunks[..4] {
            b"fmt " => {
                // PCM, four channels, 48 kHz. Reject unknown layouts.
                if payload.get(..8)? != [1, 0, 4, 0, 128, 187, 0, 0] {
                    return None;
                }
                width = match payload.get(14..16)? {
                    [16, 0] => Some(2),
                    [24, 0] => Some(3),
                    _ => return None,
                };
            }
            b"data" => {
                let width = width?;
                let stride = width * 4;
                if len == 0 || !len.is_multiple_of(stride) {
                    return None;
                }
                let frames = len / stride;
                let count = frames.div_ceil(960); // 20 ms
                let mut levels = vec![[0.0_f32; 2]; count];
                for (i, frame) in payload.chunks_exact(stride).enumerate() {
                    let pair = &mut levels[i * count / frames];
                    for (peak, sample) in
                        pair.iter_mut().zip(frame[2 * width..].chunks_exact(width))
                    {
                        // The high 16 bits also suffice for 24-bit actuator levels.
                        let value = i16::from_le_bytes([sample[width - 2], sample[width - 1]]);
                        *peak = peak.max(value.unsigned_abs() as f32 / 32768.0);
                    }
                }
                return Some(Wave {
                    levels,
                    duration: frames as f64 / 48000.0,
                });
            }
            _ => {}
        }
        chunks = chunks.get(8 + len + (len & 1)..)?;
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn stereo_envelope_ignores_audio_and_handles_padding() {
        for width in [2usize, 3] {
            let mut data =
                b"RIFF\0\0\0\0WAVEJUNK\x01\0\0\0x\0fmt \x10\0\0\0\x01\0\x04\0\x80\xbb\0\0\0\0\0\0"
                    .to_vec();
            data.extend([4 * width as u8, 0, 8 * width as u8, 0]);
            data.extend(b"data");
            let len = 1920 * 4 * width;
            data.extend((len as u32).to_le_bytes());
            let start = data.len();
            data.resize(start + len, 0);
            data[start + width - 1] = 127;
            data[start + width * 3 - 1] = 128;
            data[start + len - 1] = 64;
            let wave = decode(&data).unwrap();
            assert_eq!(wave.duration, 0.04);
            assert_eq!(wave.levels, [[1., 0.], [0., 0.5]]);
            data.pop();
            assert!(decode(&data).is_none());
        }
    }
}
