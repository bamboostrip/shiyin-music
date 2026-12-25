//! 加密/编码原语 —— 1:1 对应 .NET 的 `util/KGUtils.cs` + `util/KGCrypto.cs`。
//!
//! Phase 0 只实现签名链路用到的：[`md5_str`] / [`random_string`] / [`calc_new_mid`] /
//! [`decode_lyrics`]（KRC）。AES-256/128（登录 t1/t2、设备注册）和 RSA（登录 pk）
//! 留到 Phase 4（注释见文末），届时在 Cargo.toml 解开 aes/cbc/cipher/rsa/num-bigint。
//
// cipher 0.5 的 `Array::from_slice` 被标记 deprecated（建议 TryFrom），但它在此处
// 用法正确且无替代更简洁，故模块级静默。
#![allow(deprecated)]

use std::io::Read;

use base64::Engine;
use digest::Digest;
use md5::Md5;

/// KgUtils.RandomString 用的字符表
const RANDOM_CHARS: &[u8] = b"1234567890ABCDEFGHIJKLMNOPQRSTUVWXYZ";

/// KgUtils.RandomString —— 生成指定长度的随机字符串（大写字母+数字）。
pub fn random_string(length: usize) -> String {
    (0..length)
        .map(|_| {
            let idx = rand::random_range(0..RANDOM_CHARS.len());
            RANDOM_CHARS[idx] as char
        })
        .collect()
}

/// KgUtils.Md5 —— 小写 hex MD5。
///
/// **怪癖**：空串返回空串（与 .NET 一致，标准 md5 会返回
/// `d41d8cd98f00b204e9800998ecf8427e`）。调用方注意：`mid` 派生时若 dfid 为空
/// 会走到这里，要和 .NET 行为对齐。
pub fn md5_str(input: &str) -> String {
    if input.is_empty() {
        return String::new();
    }
    let mut hasher = Md5::new();
    hasher.update(input.as_bytes());
    hex::encode(hasher.finalize())
}

/// KgUtils.CalcNewMid —— 把 guid(d5(dfid)) 视为 128 位无符号整数，
/// 输出其十进制字符串。
///
/// .NET 用 `BigInteger.Parse("0"+md5hex, HexNumber)`，前置 "0" 仅是为了规避
/// 负数符号；md5 恰好 128 位，用 u128 等价且无需 num-bigint。
pub fn calc_new_mid(guid: &str) -> String {
    let md5_hex = md5_str(guid);
    if md5_hex.is_empty() {
        return "0".to_string();
    }
    u128::from_str_radix(&md5_hex, 16)
        .expect("md5 hex 必然是合法的 128 位十六进制")
        .to_string()
}

// ===== KRC 歌词解码 =====

/// KGCrypto.DecodeLyrics —— KRC 歌词解密。
///
/// 流程：base64 解码 → 丢弃前 4 字节 → 用 16 字节循环 key 异或 → zlib 解压 → UTF-8。
/// 任何一步失败返回空串（与 .NET 的 try/catch 一致）。
pub fn decode_lyrics(base64_str: &str) -> String {
    if base64_str.is_empty() {
        return String::new();
    }
    let bytes = match base64::engine::general_purpose::STANDARD.decode(base64_str) {
        Ok(b) => b,
        Err(_) => return String::new(),
    };
    if bytes.len() <= 4 {
        return String::new();
    }

    let en_key: [u8; 16] = [
        64, 71, 97, 119, 94, 50, 116, 71, 81, 54, 49, 45, 206, 210, 110, 105,
    ];

    let krc: Vec<u8> = bytes[4..]
        .iter()
        .enumerate()
        .map(|(i, &b)| b ^ en_key[i % en_key.len()])
        .collect();

    use flate2::read::ZlibDecoder;
    let mut decoder = ZlibDecoder::new(&krc[..]);
    let mut out = String::new();
    if decoder.read_to_string(&mut out).is_err() {
        return String::new();
    }
    out
}

// ===== Phase 4：AES + RSA（登录 / 设备注册 / 歌单删除）=====

use aes::cipher::{Array, BlockCipherDecrypt, BlockCipherEncrypt, KeyInit};
use aes::{Aes128, Aes256};

/// 通用 AES 加密结果（对应 .NET 返回的 (hexStr/base64Str, tempKey)）。
pub struct AesEncryptResult {
    /// 密文（AesEncrypt 小写 hex；PlaylistAesEncrypt base64）
    pub cipher_text: String,
    /// 临时 key（明文回传给对端，由它用 RSA 加密传输）
    pub temp_key: String,
}

/// KGCrypto.AesEncrypt（AES-256-CBC，PKCS7）。
///
/// 不传 key/iv 时：随机生成 tempKey(16 字符)，key=md5(tempKey) 的 32 字符 hex 作
/// 32 字节 AES key，iv=该 hex 末 16 字符作 16 字节 IV，密文小写 hex。
/// 显式传 key+iv 时（登录 t1/t2/p3），直接用其 UTF-8 字节。
pub fn aes_encrypt(data: &str, key: Option<&str>, iv: Option<&str>) -> AesEncryptResult {
    let (actual_key, actual_iv, temp_key): (String, String, String) = match (key, iv) {
        (Some(k), Some(iv)) if !k.is_empty() && !iv.is_empty() => {
            (k.to_string(), iv.to_string(), k.to_string())
        }
        _ => {
            let tk = match key {
                Some(k) if !k.is_empty() => k.to_string(),
                _ => random_string(16).to_lowercase(),
            };
            let md5k = md5_str(&tk);
            let iv = md5k[md5k.len() - 16..].to_string();
            (md5k, iv, tk)
        }
    };

    let cipher =
        cbc_encrypt::<Aes256>(data.as_bytes(), actual_key.as_bytes(), actual_iv.as_bytes());
    AesEncryptResult {
        cipher_text: hex::encode(cipher),
        temp_key,
    }
}

/// KGCrypto.AesDecrypt（AES-256-CBC，hex 密文，key 为 tempKey 明文）。
///
/// 保留作为与 .NET 行为一致的「会 panic」参照实现；解析不可信上游响应
/// 一律走 [`try_aes_decrypt`]。
#[allow(dead_code)]
pub fn aes_decrypt(hex_data: &str, key: &str) -> String {
    let md5k = md5_str(key);
    let iv = md5k[md5k.len() - 16..].to_string();
    let cipher = hex::decode(hex_data).expect("AES 解密输入须为合法 hex");
    let plain = cbc_decrypt::<Aes256>(&cipher, md5k.as_bytes(), iv.as_bytes());
    String::from_utf8(plain).expect("AES 解密结果须为合法 UTF-8")
}

/// 与 [`aes_decrypt`] 相同的 AES-256-CBC/PKCS7 解密，但输入非法
/// （hex 不合法、长度不是 16 字节倍数、填充非法、明文非 UTF-8）时返回
/// `None` 而不是 panic。
///
/// 解析不可信的上游响应专用：`secu_params` 可能损坏或被错误的 key 加密，
/// 不能让一次脏响应把引擎打崩（即便 FRB 会兜底成异常，界面上也只是一条
/// 难懂的 panic 文案）。
pub fn try_aes_decrypt(hex_data: &str, key: &str) -> Option<String> {
    if key.is_empty() {
        return None;
    }
    let cipher_data = hex::decode(hex_data).ok()?;
    let md5k = md5_str(key);
    let iv = md5k.get(md5k.len().checked_sub(16)?..)?;
    let plain = cbc_decrypt_checked::<Aes256>(&cipher_data, md5k.as_bytes(), iv.as_bytes())?;
    String::from_utf8(plain).ok()
}

/// KGCrypto.PlaylistAesEncrypt（AES-128-CBC，base64 密文）。
///
/// 设备注册/歌单删除用：key=随机 6 字符，encryptKey=md5(key) 前 16 字符，
/// iv=后 16 字符，密文 base64。
pub fn playlist_aes_encrypt(json: &str) -> AesEncryptResult {
    let key = random_string(6).to_lowercase();
    let md5k = md5_str(&key);
    let encrypt_key = &md5k[..16];
    let iv = &md5k[16..32];
    let cipher = cbc_encrypt::<Aes128>(json.as_bytes(), encrypt_key.as_bytes(), iv.as_bytes());
    AesEncryptResult {
        cipher_text: base64::engine::general_purpose::STANDARD.encode(cipher),
        temp_key: key,
    }
}

/// KGCrypto.PlaylistAesDecrypt（AES-128-CBC，base64 密文）。
///
/// 当前仅未启用的 `services/register.rs` 与单元测试使用；在线云盘路径统一走
/// 不 panic 的 [`playlist_aes_decrypt_response`]，此处按 .NET 原实现保留。
#[allow(dead_code)]
pub fn playlist_aes_decrypt(base64_data: &str, key: &str) -> String {
    let cipher = base64::engine::general_purpose::STANDARD
        .decode(base64_data)
        .expect("Playlist AES 解密输入须为合法 base64");
    let plain =
        playlist_aes_decrypt_bytes(&cipher, key).expect("Playlist AES 解密失败：密文或填充非法");
    String::from_utf8(plain).expect("Playlist AES 解密结果须为合法 UTF-8")
}

/// KGCrypto.PlaylistAesDecrypt(byte[], key) —— 原始密文字节 AES-128-CBC/PKCS7 解密。
///
/// key=md5(key) 前 16 字符、iv=md5(key) 后 16 字符的 UTF-8 字节。
/// 输入非法（key 为空、密文为空/非 16 字节倍数、PKCS7 填充非法）返回 `None`，不 panic。
pub fn playlist_aes_decrypt_bytes(encrypted: &[u8], key: &str) -> Option<Vec<u8>> {
    let md5k = md5_str(key);
    let encrypt_key = md5k.get(..16)?;
    let iv = md5k.get(16..32)?;
    cbc_decrypt_checked::<Aes128>(encrypted, encrypt_key.as_bytes(), iv.as_bytes())
}

/// KGCrypto.Aes256CbcEncryptBytes —— 原始字节 AES-256-CBC/PKCS7 加密（CSCC 报文用）。
///
/// 仅当 `key` 为 32 字节且 `iv` 为 16 字节时返回密文，否则 `None`（不 panic）。
#[allow(dead_code)]
pub fn aes256_cbc_encrypt_bytes(data: &[u8], key: &[u8], iv: &[u8]) -> Option<Vec<u8>> {
    if key.len() != 32 || iv.len() != 16 {
        return None;
    }
    Some(cbc_encrypt::<Aes256>(data, key, iv))
}

/// KGCrypto.Aes256CbcDecryptBytes —— 原始字节 AES-256-CBC/PKCS7 解密（CSCC 会话响应用）。
///
/// 校验 key(32)/iv(16) 长度、密文非空且为 16 字节倍数、PKCS7 填充合法
/// （严格校验所有填充字节）；任何失败返回 `None`，不 panic。
#[allow(dead_code)]
pub fn aes256_cbc_decrypt_bytes(encrypted: &[u8], key: &[u8], iv: &[u8]) -> Option<Vec<u8>> {
    if key.len() != 32 || iv.len() != 16 {
        return None;
    }
    cbc_decrypt_checked::<Aes256>(encrypted, key, iv)
}

/// KGCrypto.ZlibCompress —— RFC1950 zlib 压缩（等价 Node.js zlib.deflateSync）。
#[allow(dead_code)]
pub fn zlib_compress(data: &[u8]) -> Vec<u8> {
    use std::io::Write;
    let mut encoder = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::default());
    encoder
        .write_all(data)
        .expect("zlib 压缩写入内存缓冲不会失败");
    encoder.finish().expect("zlib 压缩结束不会失败")
}

/// KGCrypto.PlaylistAesDecryptResponse —— 从上游响应中提取密文并解密为 JSON。
///
/// 1:1 对齐 .NET：
/// 1. 先尝试把 `response_bytes` 直接当密文解密并解析 JSON；
/// 2. 否则把 `response_bytes` 当 JSON：对象取 `data` 字符串、JSON 字符串取其值，
///    JSON 解析失败则整体按 UTF-8 文本处理；
/// 3. 文本 trim 后为空返回 `None`；base64 标准解码 → AES-128 解密 → JSON 解析，
///    任一步失败返回 `None`（不 panic，面向不可信的上游响应）。
#[allow(dead_code)]
pub fn playlist_aes_decrypt_response(
    response_bytes: &[u8],
    key: &str,
) -> Option<serde_json::Value> {
    if let Some(plain) = playlist_aes_decrypt_bytes(response_bytes, key) {
        if let Ok(value) = serde_json::from_slice(&plain) {
            return Some(value);
        }
    }

    let encrypted_content = match serde_json::from_slice::<serde_json::Value>(response_bytes) {
        Ok(serde_json::Value::Object(map)) => {
            map.get("data").and_then(|v| v.as_str()).map(str::to_owned)
        }
        Ok(serde_json::Value::String(s)) => Some(s),
        Ok(_) => None,
        Err(_) => Some(String::from_utf8_lossy(response_bytes).into_owned()),
    }?;

    let trimmed = encrypted_content.trim();
    if trimmed.is_empty() {
        return None;
    }
    let cipher = base64::engine::general_purpose::STANDARD
        .decode(trimmed)
        .ok()?;
    let plain = playlist_aes_decrypt_bytes(&cipher, key)?;
    serde_json::from_slice(&plain).ok()
}

/// KGCrypto.ParseJsonOrWrapRawResponse —— 尝试解析 JSON，失败则包装为
/// `{"__raw_base64__": "<标准 base64>"}`。
pub fn parse_json_or_wrap_raw_response(response_bytes: &[u8]) -> serde_json::Value {
    match serde_json::from_slice(response_bytes) {
        Ok(value) => value,
        Err(_) => serde_json::json!({
            "__raw_base64__": base64::engine::general_purpose::STANDARD.encode(response_bytes)
        }),
    }
}

const BLOCK_SIZE: usize = 16;

/// PKCS7 填充。
fn pkcs7_pad(data: &[u8]) -> Vec<u8> {
    let pad = BLOCK_SIZE - (data.len() % BLOCK_SIZE);
    let mut out = data.to_vec();
    out.extend(std::iter::repeat_n(pad as u8, pad));
    out
}

/// PKCS7 去填充（失败 panic，与 .NET TransformFinalBlock 一致）。
fn pkcs7_unpad(data: &[u8]) -> Vec<u8> {
    let pad = *data.last().expect("PKCS7 去填充：空数据") as usize;
    assert!(
        pad > 0 && pad <= BLOCK_SIZE,
        "PKCS7 去填充：非法填充值 {pad}"
    );
    data[..data.len() - pad].to_vec()
}

/// 手写 CBC 加密（PKCS7）：用 aes 的逐块原语，避免 cbc 0.2 不稳定的上层 API。
fn cbc_encrypt<Aes>(data: &[u8], key: &[u8], iv: &[u8]) -> Vec<u8>
where
    Aes: BlockCipherEncrypt + KeyInit,
{
    let cipher = Aes::new(Array::from_slice(key));
    let iv_arr: [u8; BLOCK_SIZE] = iv[..BLOCK_SIZE].try_into().expect("IV 须为 16 字节");
    let padded = pkcs7_pad(data);

    let mut prev = iv_arr;
    let mut out = Vec::with_capacity(padded.len());
    for chunk in padded.chunks(BLOCK_SIZE) {
        let mut block: [u8; BLOCK_SIZE] = chunk.try_into().expect("块大小");
        for i in 0..BLOCK_SIZE {
            block[i] ^= prev[i];
        }
        let block_ga = Array::from_mut_slice(&mut block);
        cipher.encrypt_block(block_ga);
        out.extend_from_slice(&block);
        prev = block;
    }
    out
}

/// 手写 CBC 解密（PKCS7）。
fn cbc_decrypt<Aes>(cipher_data: &[u8], key: &[u8], iv: &[u8]) -> Vec<u8>
where
    Aes: BlockCipherDecrypt + KeyInit,
{
    let cipher = Aes::new(Array::from_slice(key));
    let iv_arr: [u8; BLOCK_SIZE] = iv[..BLOCK_SIZE].try_into().expect("IV 须为 16 字节");

    let mut prev = iv_arr;
    let mut out = Vec::with_capacity(cipher_data.len());
    for chunk in cipher_data.chunks(BLOCK_SIZE) {
        let ct: [u8; BLOCK_SIZE] = chunk.try_into().expect("密文须为 16 字节倍数");
        let mut block = ct;
        let block_ga = Array::from_mut_slice(&mut block);
        cipher.decrypt_block(block_ga);
        for i in 0..BLOCK_SIZE {
            block[i] ^= prev[i];
        }
        out.extend_from_slice(&block);
        prev = ct;
    }
    pkcs7_unpad(&out)
}

/// 手写 CBC 解密（PKCS7 严格校验）：任何输入异常返回 `None`，不 panic。
///
/// 调用方须保证 `key` 长度与 `Aes` 匹配（16/32 字节）且 `iv` 为 16 字节；
/// 密文为空或非 16 字节倍数、填充值越界、任一填充字节不一致均返回 `None`。
fn cbc_decrypt_checked<Aes>(cipher_data: &[u8], key: &[u8], iv: &[u8]) -> Option<Vec<u8>>
where
    Aes: BlockCipherDecrypt + KeyInit,
{
    if cipher_data.is_empty() || !cipher_data.len().is_multiple_of(BLOCK_SIZE) {
        return None;
    }
    let iv_arr: [u8; BLOCK_SIZE] = iv.try_into().ok()?;
    let cipher = Aes::new(Array::from_slice(key));
    let mut prev = iv_arr;
    let mut out = Vec::with_capacity(cipher_data.len());
    for chunk in cipher_data.chunks(BLOCK_SIZE) {
        let ct: [u8; BLOCK_SIZE] = chunk.try_into().ok()?;
        let mut block = ct;
        cipher.decrypt_block(Array::from_mut_slice(&mut block));
        for i in 0..BLOCK_SIZE {
            block[i] ^= prev[i];
        }
        out.extend_from_slice(&block);
        prev = ct;
    }
    let pad = *out.last()? as usize;
    if pad == 0 || pad > BLOCK_SIZE || pad > out.len() {
        return None;
    }
    if !out[out.len() - pad..].iter().all(|b| *b as usize == pad) {
        return None;
    }
    out.truncate(out.len() - pad);
    Some(out)
}

// ===== RSA（登录 pk 裸模幂 / 设备注册 PKCS1）=====

use num_bigint::BigUint;
use rsa::{pkcs8::DecodePublicKey, traits::PublicKeyParts, RsaPublicKey};

/// 从 PEM 取 (n, e, key_size_bytes)。用 rsa crate 解析公钥。
fn rsa_pubkey(is_lite: bool) -> (BigUint, BigUint, usize) {
    let pem = if is_lite {
        crate::kugou::config::PUBLIC_LITE_RSA_KEY_PEM
    } else {
        crate::kugou::config::PUBLIC_RSA_KEY_PEM
    };
    let pub_key = RsaPublicKey::from_public_key_pem(&rewrap_pem(pem)).expect("解析 RSA 公钥失败");
    let bits = pub_key.n().bits();
    let key_size = bits.div_ceil(8);
    let n = BigUint::from_bytes_be(&pub_key.n().to_bytes_be());
    let e = BigUint::from_bytes_be(&pub_key.e().to_bytes_be());
    (n, e, key_size)
}

/// 把单行 base64 的 PEM 体重排成每行 64 字符（PEM 标准），避免 pem crate 拒绝。
fn rewrap_pem(pem: &str) -> String {
    let lines: Vec<&str> = pem.lines().collect();
    let header = lines.first().copied().unwrap_or("");
    let footer = lines.last().copied().unwrap_or("");
    let body: String = lines
        .iter()
        .skip(1)
        .take(lines.len().saturating_sub(2))
        .flat_map(|s| s.chars())
        .collect();
    let mut out = String::from(header);
    out.push('\n');
    for chunk in body.as_bytes().chunks(64) {
        out.push_str(std::str::from_utf8(chunk).unwrap_or_default());
        out.push('\n');
    }
    out.push_str(footer);
    out
}

/// KGCrypto.RsaEncryptNoPadding —— 裸 RSA 模幂（教科书 RSA，无 padding）。
///
/// .NET 行为：明文右填充 0 到 key_size 字节（数据在前，0 在后），作为
/// **大端无符号**整数 m；c = m^e mod n；结果**左填充** 0 到 key_size 字节；
/// 输出小写 hex（调用方按需 .to_uppercase()）。
pub fn rsa_encrypt_no_padding(data: &str, is_lite: bool) -> String {
    let (n, e, key_size) = rsa_pubkey(is_lite);
    let data_bytes = data.as_bytes();

    let mut padded = vec![0u8; key_size];
    let copy_len = data_bytes.len().min(key_size);
    padded[..copy_len].copy_from_slice(&data_bytes[..copy_len]);

    let m = BigUint::from_bytes_be(&padded);
    let c = m.modpow(&e, &n);
    let res_bytes = c.to_bytes_be();

    let mut out = vec![0u8; key_size];
    let r = res_bytes.len().min(key_size);
    out[key_size - r..].copy_from_slice(&res_bytes[..r]);
    hex::encode(out)
}

/// KGCrypto.RsaEncryptPkcs1 —— 标准 PKCS#1 v1.5。
///
/// 设备注册/歌单删除的 `p` 参数用这个。输出小写 hex（调用方 .to_uppercase()）。
pub fn rsa_encrypt_pkcs1(data: &str, is_lite: bool) -> String {
    hex::encode(rsa_encrypt_pkcs1_bytes(data.as_bytes(), is_lite))
}

/// KGCrypto.RsaEncryptPkcs1Base64 —— 标准 PKCS#1 v1.5，输出标准 base64
/// （供 CSCC /v2/gen 使用）。
#[allow(dead_code)]
pub fn rsa_encrypt_pkcs1_base64(data: &[u8], is_lite: bool) -> String {
    base64::engine::general_purpose::STANDARD.encode(rsa_encrypt_pkcs1_bytes(data, is_lite))
}

/// KGCrypto.RsaEncryptPkcs1Bytes —— PKCS#1 v1.5 加密原始字节（共享核心）。
fn rsa_encrypt_pkcs1_bytes(data: &[u8], is_lite: bool) -> Vec<u8> {
    let pem = if is_lite {
        crate::kugou::config::PUBLIC_LITE_RSA_KEY_PEM
    } else {
        crate::kugou::config::PUBLIC_RSA_KEY_PEM
    };
    let pub_key = RsaPublicKey::from_public_key_pem(&rewrap_pem(pem)).expect("解析 RSA 公钥失败");
    let mut rng = rsa::rand_core::OsRng;
    pub_key
        .encrypt(&mut rng, rsa::Pkcs1v15Encrypt, data)
        .expect("RSA PKCS1 加密失败")
}

#[cfg(test)]
mod crypto_tests {
    use super::*;

    #[test]
    fn aes256_roundtrip_with_random_key() {
        let plain = "hello 酷狗 🎵";
        let enc = aes_encrypt(plain, None, None);
        let dec = aes_decrypt(&enc.cipher_text, &enc.temp_key);
        assert_eq!(dec, plain);
    }

    #[test]
    fn try_aes_decrypt_roundtrips_valid_input() {
        for plain in ["", "a", "hello 酷狗 🎵", &"x".repeat(15), &"y".repeat(16)] {
            let enc = aes_encrypt(plain, None, None);
            assert_eq!(
                try_aes_decrypt(&enc.cipher_text, &enc.temp_key).as_deref(),
                Some(plain),
                "合法密文应能解回原文"
            );
        }
    }

    #[test]
    fn try_aes_decrypt_returns_none_instead_of_panicking() {
        // 非 hex / 空串 / 长度不合法 / 空 key：全部 None，不 panic。
        assert_eq!(try_aes_decrypt("not-hex", "key"), None);
        assert_eq!(try_aes_decrypt("", "key"), None);
        assert_eq!(try_aes_decrypt("00".repeat(15).as_str(), "key"), None);
        assert_eq!(try_aes_decrypt("00".repeat(16).as_str(), ""), None);

        // 合法长度但填充被篡改：最后一字节 XOR 0xFF 会破坏 PKCS7 填充。
        let enc = aes_encrypt("123456789012345", None, None); // 15 字节 → pad=1
        let mut raw = hex::decode(&enc.cipher_text).expect("hex");
        *raw.last_mut().expect("non-empty") ^= 0xFF;
        assert_eq!(try_aes_decrypt(&hex::encode(raw), &enc.temp_key), None);
    }

    #[test]
    fn aes256_explicit_key_produces_valid_hex() {
        let key = "5e4ef500e9597fe004bd09a46d8add98";
        let iv = "04bd09a46d8add98";
        let plain = "|1700000000000";
        let enc = aes_encrypt(plain, Some(key), Some(iv));
        assert!(enc.cipher_text.chars().all(|c| c.is_ascii_hexdigit()));
        assert!(enc.cipher_text.len().is_multiple_of(32));
    }

    #[test]
    fn playlist_aes128_roundtrip() {
        let json = r#"{"brand":"Redmi","imei":"abc123"}"#;
        let enc = playlist_aes_encrypt(json);
        let dec = playlist_aes_decrypt(&enc.cipher_text, &enc.temp_key);
        assert_eq!(dec, json);
    }

    #[test]
    fn rsa_no_padding_is_128_bytes_hex() {
        let out = rsa_encrypt_no_padding(r#"{"clienttime_ms":1,"key":"abc"}"#, true);
        assert_eq!(out.len(), 256);
        assert!(out.chars().all(|c| c.is_ascii_hexdigit()));
    }

    #[test]
    fn rsa_pkcs1_is_128_bytes_hex() {
        let out = rsa_encrypt_pkcs1(r#"{"aes":"abc","uid":"0","token":""}"#, true);
        assert_eq!(out.len(), 256);
        assert!(out.chars().all(|c| c.is_ascii_hexdigit()));
    }

    #[test]
    fn rsa_pkcs1_base64_decodes_to_128_bytes() {
        let b64 = rsa_encrypt_pkcs1_base64(br#"{"aes":"abc","uid":"0","token":""}"#, true);
        let decoded = base64::engine::general_purpose::STANDARD
            .decode(b64)
            .expect("应为合法标准 base64");
        assert_eq!(decoded.len(), 128);
    }

    #[test]
    fn aes256_cbc_bytes_roundtrip_and_rejects_bad_input() {
        let key = b"0123456789abcdef0123456789abcdef"; // 32 字节
        let iv = b"abcdef0123456789"; // 16 字节
        let cases: [&[u8]; 4] = [b"", b"a", "hello 酷狗".as_bytes(), &[b'x'; 32]];
        for plain in cases {
            let enc = aes256_cbc_encrypt_bytes(plain, key, iv).expect("合法 key/iv 应加密成功");
            assert!(!enc.is_empty());
            assert!(enc.len().is_multiple_of(16));
            let dec = aes256_cbc_decrypt_bytes(&enc, key, iv).expect("合法密文应解密成功");
            assert_eq!(dec, plain);
        }

        // key/iv 长度非法 → None，不 panic
        assert_eq!(aes256_cbc_encrypt_bytes(b"x", &key[..31], iv), None);
        assert_eq!(aes256_cbc_encrypt_bytes(b"x", key, &iv[..15]), None);
        assert_eq!(
            aes256_cbc_decrypt_bytes(b"0123456789abcdef", &key[..16], iv),
            None
        );
        assert_eq!(
            aes256_cbc_decrypt_bytes(b"0123456789abcdef", key, &iv[..8]),
            None
        );
        // 密文空 / 非 16 字节倍数 → None
        assert_eq!(aes256_cbc_decrypt_bytes(&[], key, iv), None);
        assert_eq!(aes256_cbc_decrypt_bytes(&[0u8; 15], key, iv), None);
        // 截断到首块：首块明文末字节 'f'(0x66) 不是合法 PKCS7 填充
        let enc = aes256_cbc_encrypt_bytes(b"0123456789abcdef", key, iv).expect("加密");
        assert_eq!(aes256_cbc_decrypt_bytes(&enc[..16], key, iv), None);
        // 严格校验所有填充字节：30 字节明文填充 [0x02,0x02]，
        // 翻转前一块末字节使末块尾部变为 [.., 0x02, 0x03] → 必须拒绝
        let mut enc = aes256_cbc_encrypt_bytes(&[b'a'; 30], key, iv).expect("加密");
        assert_eq!(enc.len(), 32);
        enc[15] ^= 0x01;
        assert_eq!(aes256_cbc_decrypt_bytes(&enc, key, iv), None);
    }

    #[test]
    fn playlist_aes_decrypt_bytes_roundtrip_and_rejects_bad_input() {
        let key = "test-key";
        let md5k = md5_str(key);
        let enc_key = &md5k.as_bytes()[..16];
        let iv = &md5k.as_bytes()[16..32];
        let json = br#"{"brand":"Redmi","imei":"abc123"}"#;
        let cipher = cbc_encrypt::<Aes128>(json, enc_key, iv);
        assert_eq!(
            playlist_aes_decrypt_bytes(&cipher, key).as_deref(),
            Some(&json[..])
        );

        // key 为空 / 密文空 / 非 16 字节倍数 → None
        assert_eq!(playlist_aes_decrypt_bytes(&cipher, ""), None);
        assert_eq!(playlist_aes_decrypt_bytes(&[], key), None);
        assert_eq!(playlist_aes_decrypt_bytes(&cipher[..15], key), None);
        // 同 AES-256 用例：翻转前一块末字节破坏 PKCS7 填充（[0x02,0x02] → [..,0x02,0x03]）
        let mut tampered = cbc_encrypt::<Aes128>(&[b'a'; 30], enc_key, iv);
        assert_eq!(tampered.len(), 32);
        tampered[15] ^= 0x01;
        assert_eq!(playlist_aes_decrypt_bytes(&tampered, key), None);
    }

    #[test]
    fn zlib_compress_roundtrip() {
        use flate2::read::ZlibDecoder;
        use std::io::Read;
        let data = "酷狗音乐 hello zlib".repeat(20).into_bytes();
        let compressed = zlib_compress(&data);
        assert!(!compressed.is_empty());
        let mut decoder = ZlibDecoder::new(&compressed[..]);
        let mut out = Vec::new();
        decoder.read_to_end(&mut out).expect("zlib 解压失败");
        assert_eq!(out, data);
    }

    #[test]
    fn playlist_aes_decrypt_response_handles_all_payload_shapes() {
        let json = r#"{"status":1,"data":{"name":"酷狗"}}"#;
        let enc = playlist_aes_encrypt(json);
        let expected: serde_json::Value = serde_json::from_str(json).unwrap();
        let cipher_bytes = base64::engine::general_purpose::STANDARD
            .decode(&enc.cipher_text)
            .expect("base64");

        // 1) 直接密文字节
        assert_eq!(
            playlist_aes_decrypt_response(&cipher_bytes, &enc.temp_key),
            Some(expected.clone())
        );
        // 2) {"data":"<b64密文>"}
        let wrapped = serde_json::json!({ "data": enc.cipher_text }).to_string();
        assert_eq!(
            playlist_aes_decrypt_response(wrapped.as_bytes(), &enc.temp_key),
            Some(expected.clone())
        );
        // 3) JSON 字符串
        let json_str = serde_json::to_string(&enc.cipher_text).unwrap();
        assert_eq!(
            playlist_aes_decrypt_response(json_str.as_bytes(), &enc.temp_key),
            Some(expected.clone())
        );
        // 4) 裸 base64 文本（带首尾空白）
        let bare = format!("  {}\n", enc.cipher_text);
        assert_eq!(
            playlist_aes_decrypt_response(bare.as_bytes(), &enc.temp_key),
            Some(expected)
        );
        // 5) 非法输入 → None
        assert_eq!(
            playlist_aes_decrypt_response(b"!!! not json not base64 !!!", &enc.temp_key),
            None
        );
        assert_eq!(playlist_aes_decrypt_response(b"", &enc.temp_key), None);
        assert_eq!(
            playlist_aes_decrypt_response(br#"{"data":"   "}"#, &enc.temp_key),
            None
        );
        assert_eq!(
            playlist_aes_decrypt_response(br#"{"data":123}"#, &enc.temp_key),
            None
        );
        assert_eq!(
            playlist_aes_decrypt_response(&cipher_bytes, "wrong-key"),
            None
        );
    }

    #[test]
    fn parse_json_or_wrap_raw_response_handles_json_and_raw_bytes() {
        let v = parse_json_or_wrap_raw_response(br#"{"status":1}"#);
        assert_eq!(v["status"], 1);

        let raw = b"\xff\x00not-json";
        let wrapped = parse_json_or_wrap_raw_response(raw);
        assert_eq!(
            wrapped["__raw_base64__"],
            base64::engine::general_purpose::STANDARD.encode(raw)
        );
    }
}
