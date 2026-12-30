//! Direct3D, as little as the two directions need: turning a decoded picture into colours, and a screen into what an encoder
//! takes. Both are one triangle and a pixel shader, so they also work on a PC without a graphics card.

use std::{
    sync::{Mutex, PoisonError},
    time::{Duration, Instant},
};

use windows::{
    Win32::{
        Foundation::HMODULE,
        Graphics::{
            Direct3D::{Fxc::D3DCompile, *},
            Direct3D11::*,
            Dxgi::{Common::*, DXGI_ERROR_WAS_STILL_DRAWING, IDXGIAdapter},
        },
        Media::MediaFoundation::*,
    },
    core::{Interface, PCSTR, Result, s},
};

/// BT.709 with the usual video range, like the Mac.
const SHADERS: &str = r"
cbuffer Setup : register(b0) { float2 scale; float2 last; }
SamplerState smooth : register(s0);
Texture2D first : register(t0);
Texture2D second : register(t1);
struct Corner { float4 place : SV_Position; float2 at : TEXCOORD0; };

Corner corner(uint id : SV_VertexID) {
    Corner c;
    c.at = float2((id << 1) & 2, id & 2);
    c.place = float4(c.at * float2(2, -2) + float2(-1, 1), 0, 1);
    return c;
}

// Windows gives the pictures of a turned screen unturned. These turn them, as far as the screen is.
Corner quarter(uint id : SV_VertexID) { Corner c = corner(id); c.at = float2(c.at.y, 1 - c.at.x); return c; }
Corner half_way(uint id : SV_VertexID) { Corner c = corner(id); c.at = 1 - c.at; return c; }
Corner three_quarters(uint id : SV_VertexID) { Corner c = corner(id); c.at = float2(1 - c.at.y, c.at.x); return c; }

float4 show(Corner c) : SV_Target {
    float2 at = min(c.at * scale, last);
    float y = (first.Sample(smooth, at).r - 16 / 255.0) * (255 / 219.0);
    float2 uv = (second.Sample(smooth, at).rg - 128 / 255.0) * (255 / 224.0);
    return float4(saturate(float3(y + 1.5748 * uv.y, y - 0.1873 * uv.x - 0.4681 * uv.y, y + 1.8556 * uv.x)), 1);
}

static const float3 weights = float3(0.2126, 0.7152, 0.0722);
float luma(Corner c) : SV_Target {
    return 16 / 255.0 + dot(first.Sample(smooth, c.at).rgb, weights) * (219 / 255.0);
}
float2 chroma(Corner c) : SV_Target {
    float3 rgb = first.Sample(smooth, c.at).rgb;
    float y = dot(rgb, weights);
    return 128 / 255.0 + float2((rgb.b - y) / 1.8556, (rgb.r - y) / 1.5748) * (224 / 255.0);
}
";

/// How far a screen is turned.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Turn {
    None,
    Quarter,
    Half,
    ThreeQuarters,
}

impl Turn {
    pub fn of(rotation: DXGI_MODE_ROTATION) -> Self {
        match rotation {
            DXGI_MODE_ROTATION_ROTATE90 => Self::Quarter,
            DXGI_MODE_ROTATION_ROTATE180 => Self::Half,
            DXGI_MODE_ROTATION_ROTATE270 => Self::ThreeQuarters,
            _ => Self::None,
        }
    }

    /// The size of a picture after that.
    pub fn size(self, (width, height): (u32, u32)) -> (u32, u32) {
        match self {
            Self::None | Self::Half => (width, height),
            Self::Quarter | Self::ThreeQuarters => (height, width),
        }
    }
}

pub struct Gpu {
    pub device: ID3D11Device,
    pub context: ID3D11DeviceContext,
    /// `None` on a PC without one: Windows then draws on the processor.
    pub manager: Option<IMFDXGIDeviceManager>,
    /// One for each `Turn`.
    corners: [ID3D11VertexShader; 4],
    show: ID3D11PixelShader,
    luma: ID3D11PixelShader,
    chroma: ID3D11PixelShader,
    smooth: ID3D11SamplerState,
    setup: ID3D11Buffer,
    /// Drawing takes several calls that belong together, and two encoders may draw at the same time.
    drawing: Mutex<()>,
}

// Direct3D 11 objects may be used from any thread, and the context is told to expect it in `new`.
unsafe impl Send for Gpu {}
unsafe impl Sync for Gpu {}

impl Gpu {
    /// `adapter`: the one a screen is connected to, or `None` for the usual one. A graphics card that is only just waking may
    /// refuse. That is an error and worth another try: Windows' own drawing on the processor can't see a screen.
    pub fn new(adapter: Option<&IDXGIAdapter>) -> Result<Self> {
        let video = D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT;
        let kind = if adapter.is_some() {
            D3D_DRIVER_TYPE_UNKNOWN
        } else {
            D3D_DRIVER_TYPE_HARDWARE
        };
        let (device, context, has_video) = match create(adapter, kind, video) {
            Ok((device, context)) => (device, context, true),
            Err(_) => create(adapter, kind, D3D11_CREATE_DEVICE_BGRA_SUPPORT)
                .or_else(|error| match adapter {
                    Some(_) => Err(error),
                    None => create(None, D3D_DRIVER_TYPE_WARP, D3D11_CREATE_DEVICE_BGRA_SUPPORT),
                })
                .map(|(device, context)| (device, context, false))?,
        };
        unsafe {
            let _ = context
                .cast::<ID3D11Multithread>()?
                .SetMultithreadProtected(true);
            let manager = if has_video {
                let (mut token, mut manager) = (0, None);
                MFCreateDXGIDeviceManager(&mut token, &mut manager)?;
                let manager = manager.expect("made by the call above");
                manager.ResetDevice(&device, token)?;
                Some(manager)
            } else {
                None
            };

            let pixel = |name| -> Result<ID3D11PixelShader> {
                let code = compile(name, s!("ps_4_0"))?;
                let mut shader = None;
                device.CreatePixelShader(bytes(&code), None, Some(&mut shader))?;
                Ok(shader.expect("made by the call above"))
            };
            let corner = |name| -> Result<ID3D11VertexShader> {
                let code = compile(name, s!("vs_4_0"))?;
                let mut shader = None;
                device.CreateVertexShader(bytes(&code), None, Some(&mut shader))?;
                Ok(shader.expect("made by the call above"))
            };
            let (mut smooth, mut setup) = (None, None);
            device.CreateSamplerState(
                &D3D11_SAMPLER_DESC {
                    Filter: D3D11_FILTER_MIN_MAG_MIP_LINEAR,
                    AddressU: D3D11_TEXTURE_ADDRESS_CLAMP,
                    AddressV: D3D11_TEXTURE_ADDRESS_CLAMP,
                    AddressW: D3D11_TEXTURE_ADDRESS_CLAMP,
                    ComparisonFunc: D3D11_COMPARISON_NEVER,
                    ..Default::default()
                },
                Some(&mut smooth),
            )?;
            device.CreateBuffer(
                &D3D11_BUFFER_DESC {
                    ByteWidth: 16,
                    Usage: D3D11_USAGE_DEFAULT,
                    BindFlags: D3D11_BIND_CONSTANT_BUFFER.0 as u32,
                    ..Default::default()
                },
                None,
                Some(&mut setup),
            )?;
            Ok(Self {
                show: pixel(s!("show"))?,
                luma: pixel(s!("luma"))?,
                chroma: pixel(s!("chroma"))?,
                corners: [
                    corner(s!("corner"))?,
                    corner(s!("quarter"))?,
                    corner(s!("half_way"))?,
                    corner(s!("three_quarters"))?,
                ],
                smooth: smooth.expect("made by the call above"),
                setup: setup.expect("made by the call above"),
                device,
                context,
                manager,
                drawing: Mutex::default(),
            })
        }
    }

    pub fn texture(
        &self,
        (width, height): (u32, u32),
        format: DXGI_FORMAT,
        bind: D3D11_BIND_FLAG,
    ) -> Result<ID3D11Texture2D> {
        let mut texture = None;
        let description = D3D11_TEXTURE2D_DESC {
            Width: width,
            Height: height,
            MipLevels: 1,
            ArraySize: 1,
            Format: format,
            SampleDesc: DXGI_SAMPLE_DESC {
                Count: 1,
                Quality: 0,
            },
            Usage: D3D11_USAGE_DEFAULT,
            BindFlags: bind.0 as u32,
            ..Default::default()
        };
        unsafe {
            self.device
                .CreateTexture2D(&description, None, Some(&mut texture))?
        };
        Ok(texture.expect("made by the call above"))
    }

    /// A texture the processor can read. Slow; only for a PC without a video encoder in its graphics card.
    pub fn readable(&self, like: &ID3D11Texture2D) -> Result<ID3D11Texture2D> {
        let (mut description, mut texture) = (D3D11_TEXTURE2D_DESC::default(), None);
        unsafe {
            like.GetDesc(&mut description);
            description.Usage = D3D11_USAGE_STAGING;
            description.BindFlags = 0;
            description.CPUAccessFlags = D3D11_CPU_ACCESS_READ.0 as u32;
            self.device
                .CreateTexture2D(&description, None, Some(&mut texture))?;
        }
        Ok(texture.expect("made by the call above"))
    }

    /// Reads rows of a picture back. `readable` is what the function of that name made.
    pub fn read(
        &self,
        texture: &ID3D11Texture2D,
        readable: &ID3D11Texture2D,
        row: impl FnMut(usize, &[u8]),
    ) -> Result<()> {
        unsafe { self.context.CopyResource(readable, texture) };
        self.rows(readable, 0, row)
    }

    /// What was copied into `readable` before. The graphics card gets `patience` to finish that, and nothing else waits meanwhile.
    pub fn read_later(
        &self,
        readable: &ID3D11Texture2D,
        patience: Duration,
        mut row: impl FnMut(usize, &[u8]),
    ) -> Result<()> {
        let since = Instant::now();
        loop {
            match self.rows(readable, D3D11_MAP_FLAG_DO_NOT_WAIT.0 as u32, &mut row) {
                Err(error)
                    if error.code() == DXGI_ERROR_WAS_STILL_DRAWING
                        && since.elapsed() < patience =>
                {
                    std::thread::sleep(Duration::from_millis(2));
                }
                result => return result,
            }
        }
    }

    fn rows(
        &self,
        readable: &ID3D11Texture2D,
        flags: u32,
        mut row: impl FnMut(usize, &[u8]),
    ) -> Result<()> {
        let (mut description, mut mapped) = (
            D3D11_TEXTURE2D_DESC::default(),
            D3D11_MAPPED_SUBRESOURCE::default(),
        );
        unsafe {
            readable.GetDesc(&mut description);
            self.context
                .Map(readable, 0, D3D11_MAP_READ, flags, Some(&mut mapped))?;
            for y in 0..description.Height as usize {
                let start = mapped.pData.cast::<u8>().add(y * mapped.RowPitch as usize);
                row(
                    y,
                    std::slice::from_raw_parts(start, mapped.RowPitch as usize),
                );
            }
            self.context.Unmap(readable, 0);
        }
        Ok(())
    }

    /// `format` picks the plane when the texture has two.
    pub fn source(
        &self,
        texture: &ID3D11Texture2D,
        format: DXGI_FORMAT,
    ) -> Result<ID3D11ShaderResourceView> {
        let mut view = None;
        let description = D3D11_SHADER_RESOURCE_VIEW_DESC {
            Format: format,
            ViewDimension: D3D_SRV_DIMENSION_TEXTURE2D,
            Anonymous: D3D11_SHADER_RESOURCE_VIEW_DESC_0 {
                Texture2D: D3D11_TEX2D_SRV {
                    MostDetailedMip: 0,
                    MipLevels: 1,
                },
            },
        };
        unsafe {
            self.device
                .CreateShaderResourceView(texture, Some(&description), Some(&mut view))?
        };
        Ok(view.expect("made by the call above"))
    }

    pub fn target(
        &self,
        texture: &ID3D11Texture2D,
        format: DXGI_FORMAT,
    ) -> Result<ID3D11RenderTargetView> {
        let mut view = None;
        let description = D3D11_RENDER_TARGET_VIEW_DESC {
            Format: format,
            ViewDimension: D3D11_RTV_DIMENSION_TEXTURE2D,
            Anonymous: D3D11_RENDER_TARGET_VIEW_DESC_0 {
                Texture2D: D3D11_TEX2D_RTV { MipSlice: 0 },
            },
        };
        unsafe {
            self.device
                .CreateRenderTargetView(texture, Some(&description), Some(&mut view))?
        };
        Ok(view.expect("made by the call above"))
    }

    /// Draws a decoded picture into `place` (x, y, width, height) of `target`, black around it. `shown` is the part of the
    /// textures with the picture in it, because decoders round sizes up.
    pub fn show(
        &self,
        planes: &[ID3D11ShaderResourceView; 2],
        textures: (u32, u32),
        shown: (u32, u32),
        target: &ID3D11RenderTargetView,
        place: [f32; 4],
    ) {
        let part = |shown: u32, all: u32| shown as f32 / all as f32;
        let edge = |shown: u32, all: u32| (shown as f32 - 0.5) / all as f32;
        let setup = [
            part(shown.0, textures.0),
            part(shown.1, textures.1),
            edge(shown.0, textures.0),
            edge(shown.1, textures.1),
        ];
        unsafe {
            self.context
                .UpdateSubresource(&self.setup, 0, None, setup.as_ptr().cast(), 0, 0);
            self.context
                .ClearRenderTargetView(target, &[0.0, 0.0, 0.0, 1.0]);
            self.context
                .PSSetConstantBuffers(0, Some(&[Some(self.setup.clone())]));
        }
        self.draw(
            Turn::None,
            &self.show,
            &planes.each_ref().map(|plane| Some(plane.clone())),
            target,
            place,
        );
    }

    /// Makes a screen into the two planes a video encoder takes, scaling it on the way. A turned one comes out upright.
    pub fn split(
        &self,
        screen: &ID3D11ShaderResourceView,
        turn: Turn,
        luma: &ID3D11RenderTargetView,
        chroma: &ID3D11RenderTargetView,
        (width, height): (u32, u32),
    ) {
        let (screen, w, h) = ([Some(screen.clone())], width as f32, height as f32);
        self.draw(turn, &self.luma, &screen, luma, [0.0, 0.0, w, h]);
        self.draw(
            turn,
            &self.chroma,
            &screen,
            chroma,
            [0.0, 0.0, w / 2.0, h / 2.0],
        );
    }

    fn draw(
        &self,
        turn: Turn,
        shader: &ID3D11PixelShader,
        from: &[Option<ID3D11ShaderResourceView>],
        to: &ID3D11RenderTargetView,
        [x, y, width, height]: [f32; 4],
    ) {
        let _drawing = self.drawing.lock().unwrap_or_else(PoisonError::into_inner);
        unsafe {
            let context = &self.context;
            context.IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
            context.VSSetShader(&self.corners[turn as usize], None);
            context.PSSetShader(shader, None);
            context.PSSetSamplers(0, Some(&[Some(self.smooth.clone())]));
            context.OMSetRenderTargets(Some(&[Some(to.clone())]), None);
            context.PSSetShaderResources(0, Some(from));
            context.RSSetViewports(Some(&[D3D11_VIEWPORT {
                TopLeftX: x,
                TopLeftY: y,
                Width: width,
                Height: height,
                MinDepth: 0.0,
                MaxDepth: 1.0,
            }]));
            context.Draw(3, 0);
            // So that the same textures can be written again.
            context.PSSetShaderResources(0, Some(&[None, None]));
            context.OMSetRenderTargets(None, None);
        }
    }
}

fn create(
    adapter: Option<&IDXGIAdapter>,
    kind: D3D_DRIVER_TYPE,
    flags: D3D11_CREATE_DEVICE_FLAG,
) -> Result<(ID3D11Device, ID3D11DeviceContext)> {
    let (mut device, mut context) = (None, None);
    unsafe {
        D3D11CreateDevice(
            adapter,
            kind,
            HMODULE::default(),
            flags,
            Some(&[D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0]),
            D3D11_SDK_VERSION,
            Some(&mut device),
            None,
            Some(&mut context),
        )?
    };
    Ok((
        device.expect("made by the call above"),
        context.expect("made by the call above"),
    ))
}

fn compile(name: PCSTR, kind: PCSTR) -> Result<ID3DBlob> {
    let mut code = None;
    unsafe {
        D3DCompile(
            SHADERS.as_ptr().cast(),
            SHADERS.len(),
            None,
            None,
            None,
            name,
            kind,
            0,
            0,
            &mut code,
            None,
        )?
    };
    Ok(code.expect("made by the call above"))
}

fn bytes(blob: &ID3DBlob) -> &[u8] {
    unsafe { std::slice::from_raw_parts(blob.GetBufferPointer().cast(), blob.GetBufferSize()) }
}
