.pragma library

var HADITHS = [
  {
    id: "bukhari-527",
    prayers: ["dhuhr", "asr", "maghrib", "isha", "fajr"],
    arabic: "سَأَلْتُ النَّبِيَّ ﷺ: أَيُّ الْعَمَلِ أَحَبُّ إِلَى اللَّهِ؟ قَالَ: «الصَّلَاةُ عَلَى وَقْتِهَا»",
    idText: "Aku bertanya kepada Nabi SAW: Amal apakah yang paling dicintai Allah? Beliau menjawab: \"Shalat pada waktunya.\"",
    enText: "I asked the Prophet (SAW): Which deed is most beloved to Allah? He replied: \"Prayer at its appointed time.\"",
    source: "HR. Al-Bukhari no. 527 · Muslim no. 85"
  },
  {
    id: "bukhari-645",
    prayers: ["dhuhr", "asr", "maghrib", "isha", "fajr"],
    arabic: "صَلَاةُ الْجَمَاعَةِ تَفْضُلُ صَلَاةَ الْفَذِّ بِسَبْعٍ وَعِشْرِينَ دَرَجَةً",
    idText: "Shalat berjamaah lebih utama daripada shalat sendirian sebanyak dua puluh tujuh derajat.",
    enText: "Prayer offered in congregation is twenty-seven degrees superior in reward to prayer offered alone.",
    source: "HR. Al-Bukhari no. 645 · Muslim no. 650"
  },
  {
    id: "muslim-656",
    prayers: ["fajr", "isha"],
    arabic: "مَنْ صَلَّى الْعِشَاءَ فِي جَمَاعَةٍ فَكَأَنَّمَا قَامَ نِصْفَ اللَّيْلِ، وَمَنْ صَلَّى الصُّبْحَ فِي جَمَاعَةٍ فَكَأَنَّمَا صَلَّى اللَّيْلَ كُلَّهُ",
    idText: "Barangsiapa shalat Isya berjamaah seolah ia qiyamul lail separuh malam, dan barangsiapa shalat Subuh berjamaah seolah ia shalat semalaman penuh.",
    enText: "Whoever prays Isha in congregation is as if he stood half the night in prayer; whoever prays Fajr in congregation is as if he prayed the entire night.",
    source: "HR. Muslim no. 656"
  },
  {
    id: "bukhari-528",
    prayers: ["fajr", "dhuhr", "asr", "maghrib", "isha"],
    arabic: "أَرَأَيْتُمْ لَوْ أَنَّ نَهَرًا بِبَابِ أَحَدِكُمْ يَغْتَسِلُ فِيهِ كُلَّ يَوْمٍ خَمْسًا... فَذَلِكَ مِثْلُ الصَّلَوَاتِ الْخَمْسِ يَمْحُو اللَّهُ بِهَا الْخَطَايَا",
    idText: "Bayangkan seandainya ada sungai mengalir di depan pintu rumah kalian lalu ia mandi lima kali sehari... Demikianlah perumpamaan shalat lima waktu, dengannya Allah menghapus kesalahan.",
    enText: "If there were a river at your door and you bathed in it five times a day, would any filth remain? That is the likeness of the five daily prayers by which Allah erases sins.",
    source: "HR. Al-Bukhari no. 528 · Muslim no. 667"
  },
  {
    id: "muslim-666",
    prayers: ["fajr", "dhuhr", "asr", "maghrib", "isha"],
    arabic: "مَنْ تَطَهَّرَ فِي بَيْتِهِ ثُمَّ مَشَى إِلَى بَيْتٍ مِنْ بُيُوتِ اللَّهِ لِيَقْضِيَ فَرِيضَةً مِنْ فَرَائِضِ اللَّهِ، كَانَتْ خَطْوَتَاهُ إِحْدَاهُمَا تَحُطُّ خَطِيئَةً، وَالْأُخْرَى تَرْفَعُ دَرَجَةً",
    idText: "Barangsiapa bersuci di rumahnya kemudian berjalan ke rumah Allah (masjid) untuk menunaikan shalat wajib, dua langkah kakinya: satu menghapus dosa dan satu lagi mengangkat derajat.",
    enText: "Whoever purifies himself at home and walks to a house of Allah to fulfill an obligatory prayer, one step erases a sin and the next step raises him a degree.",
    source: "HR. Muslim no. 666"
  }
];

function pickHadith(prayerId, seed) {
  var id = String(prayerId || "").toLowerCase();
  var pool = [];
  for (var i = 0; i < HADITHS.length; i++) {
    if (HADITHS[i].prayers.indexOf(id) >= 0) {
      pool.push(HADITHS[i]);
    }
  }
  if (pool.length === 0) pool = HADITHS;
  if (id === "fajr" || id === "isha") {
    // Prefer Fajr/Isha congregation hadith first, rotate on alternate days
    var idx = Math.abs(Math.floor(Number(seed) || 0)) % pool.length;
    if (seed === undefined || seed === null) return HADITHS[2];
    return pool[idx];
  }
  var pickIdx = Math.abs(Math.floor(Number(seed) || 0)) % pool.length;
  return pool[pickIdx];
}
