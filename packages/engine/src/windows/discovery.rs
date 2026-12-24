//! Finding computers and being found on this network, with the mDNS that is part of Windows. Its firewall already lets that in.

use std::{
    collections::BTreeMap,
    ffi::c_void,
    net::Ipv4Addr,
    sync::{Arc, Mutex, MutexGuard, PoisonError},
};

use windows::{
    Win32::{
        Foundation::DNS_REQUEST_PENDING,
        NetworkManagement::Dns::*,
        System::SystemInformation::{ComputerNameDnsHostname, GetComputerNameExW},
    },
    core::{HSTRING, PCWSTR, PWSTR, w},
};

const SERVICE: PCWSTR = w!("_tiptop._tcp.local");

/// A computer on this network. Only a hint until it proved who it is.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Nearby {
    /// Matches `Peer.id`.
    pub id: String,
    pub name: String,
    pub look: Option<String>,
    pub address: String,
    pub port: u16,
}

type Changed = Box<dyn Fn(Vec<Nearby>) + Send + Sync>;

struct Seen {
    /// By the name of the service.
    found: Mutex<BTreeMap<String, Nearby>>,
    changed: Changed,
}

/// Looks until it is dropped.
pub struct Browser {
    cancel: DNS_SERVICE_CANCEL,
    /// Windows holds one too, and never says when it lets go, so that one is never given back. There is one browser per app.
    _seen: Arc<Seen>,
}

unsafe impl Send for Browser {}
unsafe impl Sync for Browser {}

impl Browser {
    pub fn start(changed: impl Fn(Vec<Nearby>) + Send + Sync + 'static) -> Option<Self> {
        let seen = Arc::new(Seen {
            found: Mutex::default(),
            changed: Box::new(changed),
        });
        let mut cancel = DNS_SERVICE_CANCEL::default();
        let request = DNS_SERVICE_BROWSE_REQUEST {
            Version: DNS_QUERY_REQUEST_VERSION1.0,
            QueryName: SERVICE,
            Anonymous: DNS_SERVICE_BROWSE_REQUEST_0 {
                pBrowseCallback: Some(on_found),
            },
            pQueryContext: Arc::into_raw(seen.clone()) as *mut c_void,
            ..Default::default()
        };
        let status = unsafe { DnsServiceBrowse(&request, &mut cancel) };
        (status == DNS_REQUEST_PENDING).then_some(Self {
            cancel,
            _seen: seen,
        })
    }
}

impl Drop for Browser {
    fn drop(&mut self) {
        unsafe { DnsServiceBrowseCancel(&self.cancel) };
    }
}

unsafe extern "system" fn on_found(
    status: u32,
    context: *const c_void,
    records: *const DNS_RECORDW,
) {
    let seen = unsafe { &*(context as *const Seen) };
    if status == 0 {
        let news = unsafe { read(records) };
        let all = {
            let mut found = lock(&seen.found);
            let before = found.clone();
            for (service, computer) in news {
                match computer {
                    Some(computer) => found.insert(service, computer),
                    None => found.remove(&service),
                };
            }
            (*found != before).then(|| found.values().cloned().collect())
        };
        if let Some(all) = all {
            (seen.changed)(all);
        }
    }
    unsafe { DnsFree(Some(records.cast()), DnsFreeRecordList) };
}

/// One answer: services that are there, and those that said goodbye (`None`).
unsafe fn read(records: *const DNS_RECORDW) -> Vec<(String, Option<Nearby>)> {
    let (mut services, mut texts, mut addresses) = (Vec::new(), BTreeMap::new(), BTreeMap::new());
    let mut next = records;
    while let Some(record) = unsafe { next.as_ref() } {
        next = record.pNext;
        let name = text(record.pName);
        unsafe {
            match DNS_TYPE(record.wType) {
                DNS_TYPE_PTR if record.dwTtl == 0 => {
                    services.push((text(record.Data.PTR.pNameHost), None))
                }
                DNS_TYPE_SRV if record.dwTtl == 0 => services.push((name, None)),
                DNS_TYPE_SRV => services.push((
                    name,
                    Some((text(record.Data.SRV.pNameTarget), record.Data.SRV.wPort)),
                )),
                DNS_TYPE_TEXT => {
                    let list = &raw const record.Data.TXT;
                    let first = (&raw const (*list).pStringArray).cast::<PWSTR>();
                    let pairs: BTreeMap<String, String> = (0..(*list).dwStringCount as usize)
                        .filter_map(|i| {
                            text(first.add(i).read())
                                .split_once('=')
                                .map(|(key, value)| (key.to_lowercase(), value.to_owned()))
                        })
                        .collect();
                    texts.insert(name, pairs);
                }
                DNS_TYPE_A => {
                    // In network order in memory.
                    let address = Ipv4Addr::from(record.Data.A.IpAddress.to_ne_bytes());
                    addresses.entry(name).or_insert(address);
                }
                _ => {}
            }
        }
    }
    services
        .into_iter()
        .filter_map(|(service, target)| {
            let Some((host, port)) = target else {
                return Some((service, None));
            };
            let pairs = texts.get(&service)?;
            // The instance is the part before the type. Dots and spaces in it come as they are, or behind a backslash.
            let name = service
                .split("._tiptop.")
                .next()?
                .replace("\\032", " ")
                .replace('\\', "");
            let computer = Nearby {
                id: pairs.get("id")?.to_lowercase(),
                name: crate::peers::device_name(&name),
                look: pairs
                    .get("look")
                    .map(|look| look.chars().take(24).collect()),
                address: addresses.get(&host).map_or(host, Ipv4Addr::to_string),
                port,
            };
            Some((service, Some(computer)))
        })
        .collect()
}

fn text(from: PWSTR) -> String {
    if from.is_null() {
        String::new()
    } else {
        unsafe { from.to_string() }.unwrap_or_default()
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Says that this PC can be opened, until it is dropped.
pub struct Announcement {
    instance: *mut DNS_SERVICE_INSTANCE,
}

unsafe impl Send for Announcement {}
unsafe impl Sync for Announcement {}

impl Announcement {
    pub fn start(name: &str, port: u16, id: &str, look: &str) -> Option<Self> {
        // A dot would end the name.
        let service = HSTRING::from(format!("{}._tiptop._tcp.local", name.replace('.', " ")));
        let host = HSTRING::from(format!("{}.local", computer()?));
        let values = [HSTRING::from(id), HSTRING::from(look)];
        let (keys, values) = (
            [w!("id"), w!("look")],
            values.each_ref().map(|value| PCWSTR(value.as_ptr())),
        );
        let instance = unsafe {
            DnsServiceConstructInstance(
                &service,
                &host,
                None,
                None,
                port,
                0,
                0,
                2,
                keys.as_ptr(),
                values.as_ptr(),
            )
        };
        if instance.is_null() {
            return None;
        }
        let own = Self { instance };
        let status = unsafe { DnsServiceRegister(&own.request(), None) };
        (status == DNS_REQUEST_PENDING as u32).then_some(own)
    }

    fn request(&self) -> DNS_SERVICE_REGISTER_REQUEST {
        unsafe extern "system" fn done(
            _: u32,
            _: *const c_void,
            instance: *const DNS_SERVICE_INSTANCE,
        ) {
            if !instance.is_null() {
                unsafe { DnsServiceFreeInstance(instance) };
            }
        }
        DNS_SERVICE_REGISTER_REQUEST {
            Version: DNS_QUERY_REQUEST_VERSION1.0,
            pServiceInstance: self.instance,
            pRegisterCompletionCallback: Some(done),
            ..Default::default()
        }
    }
}

impl Drop for Announcement {
    fn drop(&mut self) {
        // The instance stays: Windows may still be reading it, and it is a few hundred bytes each time hosting is turned off.
        unsafe { DnsServiceDeRegister(&self.request(), None) };
    }
}

fn computer() -> Option<String> {
    let (mut name, mut size) = ([0u16; 256], 256);
    unsafe {
        GetComputerNameExW(
            ComputerNameDnsHostname,
            Some(PWSTR(name.as_mut_ptr())),
            &mut size,
        )
    }
    .ok()?;
    String::from_utf16(&name[..size as usize]).ok()
}

#[cfg(test)]
mod tests {
    use std::{sync::mpsc, time::Duration};

    use super::*;

    #[test]
    fn a_computer_that_announces_itself_is_found_and_then_gone() {
        let (send, news) = mpsc::channel();
        let browser = Browser::start(move |all| {
            let _ = send.send(all);
        })
        .unwrap();
        let id = format!("{:032x}", std::process::id());
        // Its own name: other tests announce one too, and Windows would number them.
        let name = format!("Nearby {}", std::process::id());
        let announced = Announcement::start(&name, 47110, &id, "tower-classic").unwrap();
        let wait = |there: bool| {
            let mut last = Vec::new();
            for _ in 0..20 {
                if let Ok(all) = news.recv_timeout(Duration::from_secs(1)) {
                    last = all;
                    if last.iter().any(|computer: &Nearby| computer.id == id) == there {
                        return last;
                    }
                }
            }
            panic!("expected {there}, last heard {last:?}")
        };
        let found = wait(true)
            .into_iter()
            .find(|computer| computer.id == id)
            .unwrap();
        println!("{found:?}");
        assert_eq!(
            (found.name.as_str(), found.look.as_deref(), found.port),
            (name.as_str(), Some("tower-classic"), 47110)
        );
        drop(announced);
        wait(false);
        drop(browser);
    }
}
