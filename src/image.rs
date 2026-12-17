//! Read-only Mach-O view. Resolve functions from their arm64 instructions
//! rather than assuming that the linker kept any particular address.
use std::{collections::HashMap, ops::Range};

fn word(bytes: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_le_bytes(*bytes.get(at..)?.first_chunk()?))
}

fn pointer(bytes: &[u8], at: usize) -> Option<usize> {
    Some(usize::from_le_bytes(*bytes.get(at..)?.first_chunk()?))
}

#[derive(Default)]
struct Section<'a> {
    address: usize,
    bytes: &'a [u8],
}
impl Section<'_> {
    fn at(&self, address: usize, size: usize) -> Option<&[u8]> {
        self.bytes
            .get(address.checked_sub(self.address)?..)?
            .get(..size)
    }
}

// Ignore the destinations of branches and page-relative references. Keep
// the register layout, opcodes, control flow and ordinary field accesses.
// This identifies functions inside a signed client, not its authenticity.
fn signature(code: &[u8]) -> u64 {
    let mut hash = 0xcbf29ce484222325u64;
    let mut page = None;
    for bytes in code.chunks_exact(4) {
        let mut op = u32::from_le_bytes(bytes.try_into().unwrap());
        // Only the next instruction can use this ADRP for normalization.
        // A longer window risks masking a field after register reuse.
        let previous = page.take();
        if op & 0x7c000000 == 0x14000000 {
            op &= 0xfc000000;
        } else if op & 0x1f000000 == 0x10000000 {
            op &= 0x9f00001f;
            if op & 0x80000000 != 0 {
                page = Some(op & 31);
            }
        } else if previous == Some((op >> 5) & 31)
            && (op & 0x7f000000 == 0x11000000 || op & 0x3b000000 == 0x39000000)
        {
            op &= 0xffc003ff;
        }
        hash = (hash ^ u64::from(op)).wrapping_mul(0x100000001b3);
    }
    hash
}

#[derive(Default)]
pub(crate) struct Image<'a> {
    code: Section<'a>,
    tables: Section<'a>,
    constants: Section<'a>,
    data: Range<usize>,
    functions: Vec<usize>,
    unique: HashMap<u64, usize>,
    file: bool,
}

impl<'a> Image<'a> {
    // The loader validates the executable before this runs. Read only text,
    // constants and function boundaries. Never borrow mutable game data.
    pub fn parse(
        header: &[u8],
        base: usize,
        read: impl Fn(usize, usize, usize) -> Option<&'a [u8]>,
    ) -> Option<Self> {
        if word(header, 0)? != 0xfeedfacf || word(header, 4)? != 0x100000c || word(header, 12)? != 2
        {
            return None;
        }
        let mut commands = header.get(32..)?.get(..word(header, 20)? as usize)?;
        let mut image = Self {
            file: base == 0,
            ..Self::default()
        };
        let mut origin = None;
        let mut link = None;
        let mut starts = None;
        for _ in 0..word(header, 16)? {
            let size = word(commands, 4)? as usize;
            if size < 8 {
                return None;
            }
            let (cmd, rest) = commands.split_at_checked(size)?;
            commands = rest;
            match word(cmd, 0)? {
                0x19 => {
                    // LC_SEGMENT_64
                    let name = cmd.get(8..24)?.split(|&x| x == 0).next()?;
                    if name == b"__PAGEZERO" {
                        continue;
                    }
                    let vm = pointer(cmd, 24)?;
                    if name == b"__TEXT" {
                        origin = Some(vm)
                    }
                    let addr = base.checked_add(vm.checked_sub(origin?)?)?;
                    let len = pointer(cmd, 32)?;
                    let end = addr.checked_add(len)?;
                    match name {
                        b"__DATA" => image.data = addr..end,
                        b"__LINKEDIT" => {
                            link = Some((addr, pointer(cmd, 40)?, pointer(cmd, 48)?.min(len)))
                        }
                        b"__TEXT" | b"__DATA_CONST" => {
                            let sections = cmd.get(72..)?;
                            if sections.len() != word(cmd, 64)? as usize * 80 {
                                return None;
                            }
                            for s in sections.chunks_exact(80) {
                                let section = s[..16].split(|&x| x == 0).next()?;
                                let dst = match (name, section) {
                                    (b"__TEXT", b"__text") => &mut image.code,
                                    (b"__TEXT", b"__const") => &mut image.constants,
                                    (b"__DATA_CONST", b"__const") => &mut image.tables,
                                    _ => continue,
                                };
                                let address = addr.checked_add(pointer(s, 32)?.checked_sub(vm)?)?;
                                let n = pointer(s, 40)?;
                                if address.checked_add(n)? > end {
                                    return None;
                                }
                                *dst = Section {
                                    address,
                                    bytes: read(address, word(s, 48)? as usize, n)?,
                                };
                            }
                        }
                        _ => {}
                    }
                }
                0x26 => starts = Some((word(cmd, 8)? as usize, word(cmd, 12)? as usize)), // LC_FUNCTION_STARTS
                _ => {}
            }
        }
        let (start, file_off, len) = link?;
        let (off, count) = starts?;
        let delta = off.checked_sub(file_off)?;
        if delta.checked_add(count)? > len {
            return None;
        }
        image.index(base, read(start.checked_add(delta)?, off, count)?)?;
        Some(image)
    }

    fn index(&mut self, mut pc: usize, bytes: &[u8]) -> Option<()> {
        let mut bytes = bytes.iter();
        let end = self.code.address.checked_add(self.code.bytes.len())?;
        loop {
            let mut delta = 0usize;
            let mut shift = 0;
            loop {
                let b = *bytes.next()?;
                if shift > 28 {
                    return None;
                }
                delta |= ((b & 127) as usize) << shift;
                if b < 128 {
                    break;
                }
                shift += 7;
            }
            if delta == 0 {
                break;
            }
            pc = pc.checked_add(delta)?;
            if pc >= end {
                break;
            }
            if !pc.is_multiple_of(4) || pc < self.code.address {
                return None;
            }
            self.functions.push(pc);
        }
        self.functions.push(end);
        for pair in self.functions.windows(2) {
            let code = self.code.at(pair[0], pair[1] - pair[0])?;
            self.unique
                .entry(signature(code))
                .and_modify(|a| *a = 0)
                .or_insert(pair[0]);
        }
        Some(())
    }

    pub fn find(&self, sig: u64) -> Option<usize> {
        self.unique.get(&sig).copied().filter(|&a| a != 0)
    }

    pub fn check(&self, pc: usize, sig: u64) -> Option<usize> {
        let i = self.functions.binary_search(&pc).ok()?;
        let code = self.code.at(pc, self.functions.get(i + 1)? - pc)?;
        (signature(code) == sig).then_some(pc)
    }

    pub fn branch(&self, pc: usize) -> Option<usize> {
        let op = word(self.code.at(pc, 4)?, 0)?;
        if op & 0x7c000000 != 0x14000000 {
            return None;
        }
        pc.checked_add_signed((((op << 6) as i32) >> 4) as isize)
    }

    // ADRP followed by ADD or LDR X using the same page register.
    pub fn reference(&self, pc: usize) -> Option<usize> {
        let bytes = self.code.at(pc, 8)?;
        let (a, b) = (word(bytes, 0)?, word(bytes, 4)?);
        if a & 0x9f000000 != 0x90000000 || a & 31 != (b >> 5) & 31 {
            return None;
        }
        let pages = ((a >> 5 & 0x7ffff) << 2) | (a >> 29 & 3);
        let page =
            (pc & !4095).checked_add_signed((((pages << 11) as i32) >> 11) as isize * 4096)?;
        let scale = match b & 0xffc00000 {
            0x91000000 => 1,
            0xf9400000 => 8,
            _ => return None,
        };
        page.checked_add((b >> 10 & 4095) as usize * scale)
    }

    pub fn global(&self, pc: usize, len: usize) -> Option<usize> {
        let p = self.reference(pc)?;
        (p.is_multiple_of(8) && self.data.contains(&p) && p.checked_add(len)? <= self.data.end)
            .then_some(p)
    }
    pub fn table(&self, pc: usize, slots: usize) -> Option<usize> {
        let p = self.reference(pc)?;
        self.tables.at(p, slots.checked_mul(8)?)?;
        p.is_multiple_of(8).then_some(p)
    }
    pub fn slot(&self, p: usize) -> Option<usize> {
        let value = pointer(self.tables.at(p, 8)?, 0)?;
        // On disk dyld's chained rebases carry a 36-bit image offset.
        Some(if self.file {
            value & 0xfffffffff
        } else {
            value
        })
    }
    pub fn constant(&self, p: usize, n: usize) -> Option<&[u8]> {
        self.constants.at(p, n)
    }

    pub fn wide_string(&self, p: usize, text: &str) -> Option<()> {
        let bytes = self.constant(p, 4 * (text.len() + 1))?;
        bytes
            .iter()
            .copied()
            .eq(text
                .bytes()
                .chain([0])
                .flat_map(|x| u32::from(x).to_le_bytes()))
            .then_some(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn relocation_preserves_field_checks() {
        let digest = |ops: [u32; 4]| {
            signature(
                &ops.into_iter()
                    .flat_map(u32::to_le_bytes)
                    .collect::<Vec<_>>(),
            )
        };
        let original = [0x90000008, 0xf9400500, 0xf9408660, 0x94000001];
        let mut moved = [0xb0000008, 0xf9400900, 0xf9408660, 0x97fffffe];
        assert_eq!(digest(original), digest(moved));
        moved[2] += 1 << 10; // Change the manager field instead of the page-relative load.
        assert_ne!(digest(original), digest(moved));

        // A call or reload can reuse x8 as an object pointer.
        for overwrite in [0x94000001, 0xf9400268, 0xb9800268] {
            let mut reused = [0x90000008, 0xf9400500, overwrite, 0xf9400100];
            let before = digest(reused);
            reused[3] += 1 << 10;
            assert_ne!(before, digest(reused));
        }
    }

    #[test]
    fn ambiguous_or_incomplete_code_is_unusable() {
        let bytes = [0; 8];
        let mut image = Image {
            code: Section {
                address: 4,
                bytes: &bytes,
            },
            ..Image::default()
        };
        assert!(image.index(0, &[0x80]).is_none());
        image.index(0, &[4, 4, 0]).unwrap();
        let sig = signature(&bytes[..4]);
        assert_eq!(image.find(sig), None);
        assert_eq!(image.check(4, sig), Some(4));
        assert_eq!(image.check(12, sig), None);
        assert_eq!(image.reference(8), None);
        assert_eq!(image.slot(0), None);
        assert!(Image::parse(&bytes, 0, |_, _, _| None).is_none());
    }
}
