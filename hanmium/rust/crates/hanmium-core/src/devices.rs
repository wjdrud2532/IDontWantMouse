//! 키보드별 설정 (맥판 KeyboardDevices·KeyboardDeviceSettings 와 같은 뜻, keyboard.json 의 "devices" = Karabiner 의 devices).
//!
//! - 키보드는 제조사·제품 번호로 알아본다([`KeyboardId`]). 같은 제품 두 개는 구분하지 않는다.
//! - 키보드마다: 그 키보드에서만 바꿀 키(단순 바꾸기), 키보드 규칙을 쓰지 않기(ignore).
//! - 규칙은 조건 `device_if`·`device_unless` 로 어떤 키보드에서만 쓸 수 있다([`DeviceIdentifier`]).
//! - 키 입력이 어느 키보드에서 왔는지는 백엔드가 안다(맥: 이벤트 칸 87 의 HID 서비스, 리눅스: evdev 장치). 엔진에는
//!   [`KeySource`] 로 넘긴다.

use crate::keys::Key;
use serde_json::{json, Value};
use std::collections::HashMap;

/// 키보드를 알아보는 값(Karabiner identifiers 의 vendor_id·product_id)
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct KeyboardId {
    pub vendor: u32,
    pub product: u32,
}

impl KeyboardId {
    pub fn json(&self) -> Value {
        json!({ "vendor_id": self.vendor, "product_id": self.product, "is_keyboard": true })
    }

    pub fn from_json(v: &Value) -> Option<KeyboardId> {
        Some(KeyboardId {
            vendor: v.get("vendor_id")?.as_u64()? as u32,
            product: v.get("product_id")?.as_u64()? as u32,
        })
    }
}

/// 키 입력이 온 키보드
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct KeySource {
    pub id: KeyboardId,
    pub built_in: bool,
}

/// 조건 device_if 의 키보드 하나. 적힌 것이 모두 맞아야 그 키보드다.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct DeviceIdentifier {
    pub vendor_id: Option<u32>,
    pub product_id: Option<u32>,
    pub is_keyboard: Option<bool>,
    pub is_built_in_keyboard: Option<bool>,
}

impl DeviceIdentifier {
    pub fn from_json(v: &Value) -> DeviceIdentifier {
        DeviceIdentifier {
            vendor_id: v.get("vendor_id").and_then(Value::as_u64).map(|x| x as u32),
            product_id: v.get("product_id").and_then(Value::as_u64).map(|x| x as u32),
            is_keyboard: v.get("is_keyboard").and_then(Value::as_bool),
            is_built_in_keyboard: v.get("is_built_in_keyboard").and_then(Value::as_bool),
        }
    }

    pub fn matches(&self, d: &KeySource) -> bool {
        self.vendor_id.map_or(true, |v| v == d.id.vendor)
            && self.product_id.map_or(true, |p| p == d.id.product)
            && self.is_keyboard != Some(false)
            && self.is_built_in_keyboard.map_or(true, |b| b == d.built_in)
    }
}

/// 수정키(Caps Lock·fn 포함). 맥은 이것이 낀 바꾸기를 HID 단계에서 하고, 나머지는 엔진이 키 코드로 바꾼다.
pub const MODIFIER_KEYS: [&str; 10] = [
    "caps_lock", "left_shift", "right_shift", "left_control", "right_control", "left_option", "right_option",
    "left_command", "right_command", "fn",
];

/// 키보드 하나의 설정
#[derive(Clone, Debug, PartialEq)]
pub struct DeviceSettings {
    pub id: KeyboardId,
    pub name: String,
    pub ignore: bool,
    /// (바꿀 키, 바뀐 키) Karabiner 이름
    pub simple: Vec<(String, String)>,
}

impl DeviceSettings {
    pub fn from_json(v: &Value) -> Option<DeviceSettings> {
        let id = KeyboardId::from_json(v.get("identifiers")?)?;
        let simple = v
            .get("simple_modifications")
            .and_then(Value::as_array)
            .map(|a| {
                a.iter()
                    .filter_map(|m| {
                        let from = m.get("from")?.get("key_code")?.as_str()?;
                        let to = m.get("to")?.as_array()?.first()?.get("key_code")?.as_str()?;
                        Some((from.to_string(), to.to_string()))
                    })
                    .collect()
            })
            .unwrap_or_default();
        Some(DeviceSettings {
            id,
            name: v.get("name").and_then(Value::as_str).map(String::from)
                .unwrap_or_else(|| format!("키보드 {}:{}", id.vendor, id.product)),
            ignore: v.get("ignore").and_then(Value::as_bool).unwrap_or(false),
            simple,
        })
    }

    pub fn json(&self) -> Value {
        let mut out = json!({ "identifiers": self.id.json(), "name": self.name });
        if self.ignore {
            out["ignore"] = json!(true);
        }
        if !self.simple.is_empty() {
            out["simple_modifications"] = self
                .simple
                .iter()
                .map(|(f, t)| json!({ "from": { "key_code": f }, "to": [{ "key_code": t }] }))
                .collect();
        }
        out
    }

    fn is_modifier(name: &str) -> bool {
        MODIFIER_KEYS.contains(&name)
    }

    /// 수정키가 낀 바꾸기(맥은 HID 단계 UserKeyMapping 으로)
    pub fn modifier_pairs(&self) -> Vec<(String, String)> {
        self.simple.iter().filter(|(f, t)| Self::is_modifier(f) || Self::is_modifier(t)).cloned().collect()
    }

    /// 엔진이 규칙보다 먼저 키 코드로 바꿀 것. with_modifiers 가 참이면 수정키가 낀 것도 넣는다(수정키를 직접 다루는
    /// 백엔드: 리눅스 evdev·윈도우).
    pub fn key_map(&self, with_modifiers: bool) -> HashMap<Key, Key> {
        self.simple
            .iter()
            .filter(|(f, t)| with_modifiers || !(Self::is_modifier(f) || Self::is_modifier(t)))
            .filter_map(|(f, t)| Some((Key::named(f)?, Key::named(t)?)))
            .filter(|(f, t)| f != t)
            .collect()
    }
}

/// keyboard.json 의 "devices"
pub fn devices_from_json(root: &Value) -> Vec<DeviceSettings> {
    root.get("devices").and_then(Value::as_array).map(|a| a.iter().filter_map(DeviceSettings::from_json).collect())
        .unwrap_or_default()
}
