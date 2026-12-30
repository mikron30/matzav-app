package com.mikron30.matzav.car;

/** Pure view policy for the development-only car surface. Never infer availability
 * from a missing or offline profile. Mirrors the mobile timer precedence. */
public final class CarStatusPolicy {
    private CarStatusPolicy() {}

    public static String effectiveActivity(String current, Long meetingEnd, String previous,
                                           Long abroadStart, Long abroadEnd, long now) {
        if ("onCall".equals(current) || "sleeping".equals(current)) return current;
        if ("meeting".equals(current)) {
            if (meetingEnd == null || now < meetingEnd) return current;
            current = previous;
        }
        if (abroadStart != null && abroadEnd != null &&
                abroadStart < abroadEnd && abroadStart <= now && now < abroadEnd) return "abroad";
        return current;
    }

    public static String effectiveAvailability(String current, Long end, String previous, long now) {
        String value = "doNotDisturb".equals(current) && end != null && now >= end ? previous : current;
        return "canTalk".equals(value) ? "freeToTalk" : value;
    }

    public static String activityLabel(String v) {
        if (v == null) return "מצב לא זמין";
        switch (v) {
            case "home": return "בבית";
            case "away": return "לא בבית";
            case "work": return "בעבודה";
            case "hobby": return "בתחביב";
            case "meeting": return "בפגישה";
            case "driving": return "בנסיעה";
            case "onCall": return "בשיחה";
            case "sleeping": return "ישן";
            case "dogWalk": return "טיול עם הכלב";
            case "abroad": return "בחו״ל";
            default: return "מצב לא זמין";
        }
    }

    public static String availabilityLabel(String v) {
        if (v == null) return "זמינות לא ידועה";
        switch (v) {
            case "canTalk":
            case "freeToTalk": return "פנוי לשיחה";
            case "doNotDisturb": return "נא לא להפריע";
            default: return "זמינות לא ידועה";
        }
    }

    /** Only regular stored dialing numbers. No MMI, pause, URI, or short codes. */
    public static String dialable(String raw) {
        if (raw == null) return null;
        String cleaned = raw.trim().replaceAll("[ ()\\-]", "");
        return cleaned.matches("\\+?[0-9]{8,15}") ? cleaned : null;
    }
}
