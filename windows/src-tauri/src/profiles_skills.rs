use crate::home;
use serde_json::{json, Value};
use tauri::{AppHandle, Emitter};
use tauri_plugin_opener::OpenerExt;

/// Editing profiles live in the app data folder's Profiles folder, one JSON file each, as on the Mac.
fn profiles_request(app: &AppHandle, mut request: Value) -> Result<Value, String> {
    request["profilesDirectory"] = home::profiles_dir(app)?.into();
    let reply = home::request(request)?;
    let _ = app.emit("profiles-changed", &reply["profiles"]);
    Ok(json!({"profiles": reply["profiles"], "profile": reply["profile"]}))
}

#[tauri::command(async)]
pub fn profiles_list(app: AppHandle) -> Result<Value, String> {
    Ok(home::request(json!({"command": "profiles", "profilesDirectory": home::profiles_dir(&app)?}))?["profiles"].clone())
}

#[tauri::command(async)]
pub fn profile_save(app: AppHandle, profile: Value) -> Result<Value, String> {
    profiles_request(&app, json!({"command": "saveProfile", "profile": profile}))
}

#[tauri::command(async)]
pub fn profile_duplicate(app: AppHandle, id: String) -> Result<Value, String> {
    profiles_request(&app, json!({"command": "duplicateProfile", "profileId": id}))
}

#[tauri::command(async)]
pub fn profile_delete(app: AppHandle, id: String) -> Result<Value, String> {
    profiles_request(&app, json!({"command": "deleteProfile", "profileId": id}))
}

/// Copies the chosen audio files beside the profiles and adds them to the profile.
#[tauri::command(async)]
pub fn profile_import_sound_effects(app: AppHandle, id: String, paths: Vec<String>) -> Result<Value, String> {
    profiles_request(&app, json!({"command": "importSoundEffects", "profileId": id, "paths": paths}))
}

/// The user's skills in ~/.videro/skills, shared with the Mac, and the ones Videro ships.
fn skills_request(app: &AppHandle, mut request: Value) -> Result<Value, String> {
    let user = home::user_skills_dir().ok_or("no_home_folder")?;
    request["skillsDirectory"] = user.to_string_lossy().into_owned().into();
    if let Some(bundled) = home::bundled_skills_dir(app) {
        request["bundledSkillsDirectory"] = bundled.to_string_lossy().into_owned().into();
    }
    let reply = home::request(request)?;
    Ok(json!({"skills": reply["skills"], "skillId": reply["skillId"]}))
}

#[tauri::command(async)]
pub fn skills_list(app: AppHandle) -> Result<Value, String> {
    skills_request(&app, json!({"command": "skills"}))
}

#[tauri::command(async)]
pub fn skill_save(app: AppHandle, skill: Value) -> Result<Value, String> {
    skills_request(&app, json!({"command": "saveSkill", "skill": skill}))
}

#[tauri::command(async)]
pub fn skill_delete(app: AppHandle, id: String) -> Result<Value, String> {
    skills_request(&app, json!({"command": "deleteSkill", "skillId": id}))
}

#[tauri::command(async)]
pub fn skills_open_folder(app: AppHandle) -> Result<(), String> {
    let folder = home::user_skills_dir().ok_or("no_home_folder")?;
    std::fs::create_dir_all(&folder).map_err(|e| e.to_string())?;
    app.opener().open_path(folder.to_string_lossy(), None::<&str>).map_err(|e| e.to_string())
}
