package com.winlator.inputcontrols;

import android.content.Context;
import android.widget.Toast;

import com.winlator.core.FileUtils;

import org.json.JSONArray;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.Iterator;

/** ホームから渡された {"keyCode":"Binding名"} を、今つながっているコントローラー用の操作プロファイルにする */
public abstract class PadProfile {
    private static final int ID = 9001;

    public static String write(Context context, String padMap) {
        if (padMap == null || padMap.isEmpty()) return null;
        try {
            ArrayList<ExternalController> pads = ExternalController.getControllers();
            if (pads.isEmpty()) {
                Toast.makeText(context, "コントローラーが未接続なので割り当てを使いません", Toast.LENGTH_LONG).show();
                return null;
            }
            JSONObject map = new JSONObject(padMap);
            JSONArray bindings = new JSONArray();
            for (Iterator<String> it = map.keys(); it.hasNext(); ) {
                String key = it.next();
                JSONObject b = new JSONObject();
                b.put("keyCode", Integer.parseInt(key));
                b.put("binding", Binding.valueOf(map.getString(key)).name());
                bindings.put(b);
            }
            JSONArray controllers = new JSONArray();
            for (ExternalController pad : pads) {
                JSONObject c = new JSONObject();
                c.put("id", pad.getId());
                c.put("name", pad.getName());
                c.put("controllerBindings", bindings);
                controllers.put(c);
            }
            JSONObject data = new JSONObject();
            data.put("id", ID);
            data.put("name", "ホームの設定");
            data.put("cursorSpeed", 1.0);
            data.put("elements", new JSONArray());
            data.put("controllers", controllers);
            // 先に読み込んで、初回に付属プロファイルがコピーされるようにする（空でないとコピーされない）
            new InputControlsManager(context).getProfiles();
            // ディレクトリが無ければ getProfilesDir が作る
            FileUtils.writeString(ControlsProfile.getProfileFile(context, ID), data.toString());
            return String.valueOf(ID);
        }
        catch (Exception e) {
            android.util.Log.e("PadProfile", "pad_map failed", e);
            return null;
        }
    }
}
