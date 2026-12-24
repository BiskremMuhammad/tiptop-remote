//! H.264 and HEVC to pictures, with the decoder Windows has. H.264 is part of Windows; HEVC only with Microsoft's extension.

use windows::{
    Win32::{
        Graphics::{Direct3D11::*, Dxgi::Common::*},
        Media::MediaFoundation::*,
        System::Com::CoTaskMemFree,
    },
    core::{Error, GUID, Interface, Result},
};

use super::gpu::Gpu;

pub fn format(codec: &str) -> Option<GUID> {
    match codec {
        "h264" => Some(MFVideoFormat_H264),
        "hevc" => Some(MFVideoFormat_HEVC),
        _ => None,
    }
}

/// Whether this PC can show it. Looks it up in Windows' list, so it is quick.
pub fn can_show(codec: &str) -> bool {
    format(codec).is_some_and(|format| {
        find(
            MFT_CATEGORY_VIDEO_DECODER,
            Some(format),
            None,
            MFT_ENUM_FLAG_SYNCMFT,
        )
        .is_ok_and(|found| !found.is_empty())
    })
}

/// Windows' codecs for a format, the best first.
pub fn find(
    category: GUID,
    from: Option<GUID>,
    to: Option<GUID>,
    kind: MFT_ENUM_FLAG,
) -> Result<Vec<IMFActivate>> {
    let info = |format: GUID| MFT_REGISTER_TYPE_INFO {
        guidMajorType: MFMediaType_Video,
        guidSubtype: format,
    };
    let (from, to) = (from.map(info), to.map(info));
    let (mut list, mut count) = (std::ptr::null_mut(), 0);
    unsafe {
        MFTEnumEx(
            category,
            kind | MFT_ENUM_FLAG_SORTANDFILTER,
            from.as_ref().map(|info| info as *const _),
            to.as_ref().map(|info| info as *const _),
            &mut list,
            &mut count,
        )?;
        let found = (0..count as usize)
            .filter_map(|i| std::ptr::read(list.add(i)))
            .collect();
        CoTaskMemFree(Some(list.cast()));
        Ok(found)
    }
}

/// Two numbers in one, as Media Foundation likes it.
pub fn pair(high: u32, low: u32) -> u64 {
    u64::from(high) << 32 | u64::from(low)
}

/// A decoded picture. The decoder draws the next one into the same textures.
pub struct Decoded {
    pub planes: [ID3D11ShaderResourceView; 2],
    /// Of the textures.
    pub size: (u32, u32),
}

/// "The picture before this is complete", in H.264.
const DELIMITER: [u8; 6] = [0, 0, 0, 1, 9, 0xF0];

pub struct Decoder {
    transform: IMFTransform,
    is_h264: bool,
    /// What it decodes into. Set once it says how big.
    output: Option<Output>,
    time: i64,
}

struct Output {
    size: (u32, u32),
    /// Textures on the graphics card, or bytes the processor made.
    provides: bool,
    room: u32,
    planes: Option<Planes>,
}

struct Planes {
    textures: Vec<ID3D11Texture2D>,
    views: [ID3D11ShaderResourceView; 2],
}

impl Decoder {
    pub fn new(gpu: &Gpu, codec: &str, (width, height): (u32, u32)) -> Result<Self> {
        let missing = || Error::from(MF_E_TOPO_CODEC_NOT_FOUND);
        let format = format(codec).ok_or_else(missing)?;
        let found = find(
            MFT_CATEGORY_VIDEO_DECODER,
            Some(format),
            None,
            MFT_ENUM_FLAG_SYNCMFT,
        )?;
        let mut last = missing();
        for activate in found {
            match Self::start(gpu, &activate, format, width, height) {
                Ok(decoder) => return Ok(decoder),
                Err(error) => last = error,
            }
        }
        Err(last)
    }

    fn start(
        gpu: &Gpu,
        activate: &IMFActivate,
        format: GUID,
        width: u32,
        height: u32,
    ) -> Result<Self> {
        unsafe {
            let transform: IMFTransform = activate.ActivateObject()?;
            if let Ok(attributes) = transform.GetAttributes() {
                // One picture in, one picture out.
                let _ = attributes.SetUINT32(&MF_LOW_LATENCY, 1);
                if let Some(manager) = &gpu.manager
                    && attributes.GetUINT32(&MF_SA_D3D11_AWARE).unwrap_or(0) != 0
                {
                    // If the card can't, the decoder works on the processor.
                    let _ = transform
                        .ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, manager.as_raw() as usize);
                }
            }
            let input = MFCreateMediaType()?;
            input.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)?;
            input.SetGUID(&MF_MT_SUBTYPE, &format)?;
            input.SetUINT64(&MF_MT_FRAME_SIZE, pair(width, height))?;
            input.SetUINT32(&MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive.0 as u32)?;
            transform.SetInputType(0, &input, 0)?;
            let mut decoder = Self {
                transform,
                is_h264: format == MFVideoFormat_H264,
                output: None,
                time: 0,
            };
            decoder.choose_output()?;
            decoder
                .transform
                .ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0)?;
            decoder
                .transform
                .ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0)?;
            Ok(decoder)
        }
    }

    /// Also when the stream turns out to have another size.
    fn choose_output(&mut self) -> Result<()> {
        unsafe {
            for i in 0.. {
                let output = self.transform.GetOutputAvailableType(0, i)?;
                if output.GetGUID(&MF_MT_SUBTYPE)? != MFVideoFormat_NV12 {
                    continue;
                }
                self.transform.SetOutputType(0, &output, 0)?;
                let size = output.GetUINT64(&MF_MT_FRAME_SIZE)?;
                let info = self.transform.GetOutputStreamInfo(0)?;
                self.output = Some(Output {
                    size: ((size >> 32) as u32, size as u32),
                    provides: info.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES.0 as u32 != 0,
                    room: info.cbSize,
                    planes: None,
                });
                return Ok(());
            }
        }
        unreachable!("the loop above ends with an error")
    }

    /// `None`: it needs more before it can show something.
    pub fn decode(&mut self, gpu: &Gpu, data: &[u8]) -> Result<Option<Decoded>> {
        unsafe {
            self.feed(data)?;
            let mut newest = self.newest()?;
            if newest.is_none() && self.is_h264 {
                // Where it works on the processor, it sometimes waits for the next picture before it lets go of this one.
                // On a still screen there is no next one.
                self.feed(&DELIMITER)?;
                newest = self.newest()?;
            }
            let Some(sample) = newest else {
                return Ok(None);
            };
            let output = self.output.as_mut().expect("chosen when it started");
            output.keep(gpu, &sample)?;
            Ok(output.planes.as_ref().map(|planes| Decoded {
                planes: planes.views.clone(),
                size: output.size,
            }))
        }
    }

    unsafe fn feed(&mut self, data: &[u8]) -> Result<()> {
        unsafe {
            let buffer = MFCreateMemoryBuffer(data.len() as u32)?;
            let mut place = std::ptr::null_mut();
            buffer.Lock(&mut place, None, None)?;
            std::ptr::copy_nonoverlapping(data.as_ptr(), place, data.len());
            buffer.Unlock()?;
            buffer.SetCurrentLength(data.len() as u32)?;
            let sample = MFCreateSample()?;
            sample.AddBuffer(&buffer)?;
            // Pictures are shown as they come. The decoder only wants the times to grow.
            sample.SetSampleTime(self.time)?;
            self.time += 166_667;
            self.transform.ProcessInput(0, &sample, 0)
        }
    }

    /// The last picture that is ready.
    unsafe fn newest(&mut self) -> Result<Option<IMFSample>> {
        let mut newest = None;
        loop {
            match unsafe { self.take() } {
                Ok(sample) => newest = Some(sample),
                Err(error) if error.code() == MF_E_TRANSFORM_NEED_MORE_INPUT => return Ok(newest),
                Err(error) if error.code() == MF_E_TRANSFORM_STREAM_CHANGE => {
                    self.choose_output()?
                }
                Err(error) => return Err(error),
            }
        }
    }

    unsafe fn take(&self) -> Result<IMFSample> {
        let output = self.output.as_ref().expect("chosen when it started");
        unsafe {
            let own = if output.provides {
                None
            } else {
                let sample = MFCreateSample()?;
                sample.AddBuffer(&MFCreateMemoryBuffer(output.room)?)?;
                Some(sample)
            };
            let mut data = [MFT_OUTPUT_DATA_BUFFER {
                pSample: std::mem::ManuallyDrop::new(own),
                ..Default::default()
            }];
            let result = self.transform.ProcessOutput(0, &mut data, &mut 0);
            let [data] = data;
            drop(std::mem::ManuallyDrop::into_inner(data.pEvents));
            let sample = std::mem::ManuallyDrop::into_inner(data.pSample);
            result?;
            sample.ok_or_else(|| MF_E_TRANSFORM_NEED_MORE_INPUT.into())
        }
    }
}

impl Drop for Decoder {
    fn drop(&mut self) {
        let _ = unsafe {
            self.transform
                .ProcessMessage(MFT_MESSAGE_NOTIFY_END_STREAMING, 0)
        };
    }
}

impl Output {
    unsafe fn keep(&mut self, gpu: &Gpu, sample: &IMFSample) -> Result<()> {
        unsafe {
            let buffer = sample.GetBufferByIndex(0)?;
            let Ok(shared) = buffer.cast::<IMFDXGIBuffer>() else {
                return self.upload(gpu, &sample.ConvertToContiguousBuffer()?);
            };
            let mut texture: Option<ID3D11Texture2D> = None;
            shared.GetResource(&ID3D11Texture2D::IID, (&raw mut texture).cast())?;
            let (texture, slice) = (
                texture.ok_or(Error::from(MF_E_UNEXPECTED))?,
                shared.GetSubresourceIndex()?,
            );
            let mut description = D3D11_TEXTURE2D_DESC::default();
            texture.GetDesc(&mut description);
            self.size = (description.Width, description.Height);
            // The decoder's own textures can't be drawn from, so copy it into one that can. This stays on the card.
            let planes = match self.planes.take() {
                Some(planes) if planes.textures.len() == 1 => planes,
                _ => {
                    let copy =
                        gpu.texture(self.size, DXGI_FORMAT_NV12, D3D11_BIND_SHADER_RESOURCE)?;
                    Planes {
                        views: [
                            gpu.source(&copy, DXGI_FORMAT_R8_UNORM)?,
                            gpu.source(&copy, DXGI_FORMAT_R8G8_UNORM)?,
                        ],
                        textures: vec![copy],
                    }
                }
            };
            gpu.context.CopySubresourceRegion(
                &planes.textures[0],
                0,
                0,
                0,
                0,
                &texture,
                slice,
                None,
            );
            self.planes = Some(planes);
        }
        Ok(())
    }

    /// Without a graphics card that decodes.
    unsafe fn upload(&mut self, gpu: &Gpu, buffer: &IMFMediaBuffer) -> Result<()> {
        let (width, height) = self.size;
        let planes = match self.planes.take() {
            Some(planes) => planes,
            None => {
                let luma =
                    gpu.texture(self.size, DXGI_FORMAT_R8_UNORM, D3D11_BIND_SHADER_RESOURCE)?;
                let chroma = gpu.texture(
                    (width / 2, height / 2),
                    DXGI_FORMAT_R8G8_UNORM,
                    D3D11_BIND_SHADER_RESOURCE,
                )?;
                Planes {
                    views: [
                        gpu.source(&luma, DXGI_FORMAT_R8_UNORM)?,
                        gpu.source(&chroma, DXGI_FORMAT_R8G8_UNORM)?,
                    ],
                    textures: vec![luma, chroma],
                }
            }
        };
        unsafe {
            let (mut data, mut length) = (std::ptr::null_mut(), 0);
            buffer.Lock(&mut data, None, Some(&mut length))?;
            let all = (width * height) as usize;
            let fits = length as usize >= all + all / 2;
            if fits {
                gpu.context
                    .UpdateSubresource(&planes.textures[0], 0, None, data.cast(), width, 0);
                gpu.context.UpdateSubresource(
                    &planes.textures[1],
                    0,
                    None,
                    data.add(all).cast(),
                    width,
                    0,
                );
            }
            buffer.Unlock()?;
            self.planes = Some(planes);
            if fits {
                Ok(())
            } else {
                Err(MF_E_BUFFERTOOSMALL.into())
            }
        }
    }
}
