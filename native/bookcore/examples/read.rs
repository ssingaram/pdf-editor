//! cargo run --example read -- <kind> <file> <out>
fn main() {
    let a: Vec<String> = std::env::args().collect();
    let d = std::fs::read(&a[2]).unwrap();
    let t = std::time::Instant::now();
    let r = match a[1].as_str() { "1" => bookcore::djvu(&d), "2" => bookcore::rar(&d), "3" => bookcore::sevenz(&d), _ => bookcore::read_kfx(&d) };
    match r { Ok(v) => { println!("ok {} bytes in {:?}", v.len(), t.elapsed()); std::fs::write(&a[3], v).unwrap(); } Err(e) => println!("error {e}") }
}
