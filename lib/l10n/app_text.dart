/// Every text of the app that is not English, in one place.
///
/// One APK = English + ONE mother tongue (customer.json `language`): Hindi or Punjabi. The
/// widgets write "{mother tongue} / English" with the text from [tr]; the English half stays in the
/// widget. A new text needs a field here and a value in [hindiText] AND [punjabiText] (the
/// compiler complains otherwise).
///
/// Texts of the voter data (column labels, gender and relation words) come from the data file:
/// the build writes them in the customer's language (tools/languages.py).
library;

enum AppLanguage {
  hi,
  pa;

  /// The `language` of customer.json; missing = Hindi (all builds before there was a choice).
  static AppLanguage parse(Object? v) => switch (v) {
        null || '' || 'hi' => AppLanguage.hi,
        'pa' => AppLanguage.pa,
        _ => throw FormatException('customer.json: unknown "language" "$v"'),
      };
}

/// The fixed texts of a slip in one language.
class SlipTexts {
  const SlipTexts(
      {required this.title,
      required this.symbolCaption,
      required this.noName,
      required this.greeting});

  /// Slip title when the customer set none (or the old default "Voter Slip").
  final String title;

  /// Under the party symbol.
  final String symbolCaption;

  /// A voter without a name in any language.
  final String noName;

  /// Typed into a new WhatsApp chat before the slip image.
  final String greeting;
}

/// The English slip.
const englishSlipTexts = SlipTexts(
  title: 'Voter Slip',
  symbolCaption: 'Election Symbol',
  noName: 'Name not available',
  greeting: 'Hello 🙏 Here is your voter slip',
);

/// The app's texts. Set once at startup from customer.json, before the first screen.
AppText tr = hindiText;

AppText textFor(AppLanguage language) =>
    language == AppLanguage.pa ? punjabiText : hindiText;

class AppText {
  const AppText({
    required this.language,
    required this.englishName,
    required this.nativeName,
    required this.slip,
    required this.extraLabels,
    required this.sampleSlipLabels,
    required this.voters,
    required this.votersFound,
    required this.assembly,
    required this.ward,
    required this.hintName,
    required this.hintDetail,
    required this.genderAll,
    required this.genderMale,
    required this.genderFemale,
    required this.hasPhone,
    required this.page,
    required this.pageNumber,
    required this.years,
    required this.house,
    required this.part,
    required this.serial,
    required this.unknownRelation,
    required this.groupVoter,
    required this.groupAddress,
    required this.groupBooth,
    required this.styleWithPhoto,
    required this.styleDetailsOnly,
    required this.voiceNotHeard,
    required this.voiceHelpTitle,
    required this.voiceHelpTry,
    required this.voiceFixMic,
    required this.voiceFixOffline,
    required this.voiceFixUpdate,
    required this.voiceFixKeyboard,
    required this.autoTimeTitle,
    required this.autoTimeText,
    required this.clockTitle,
    required this.clockText,
    required this.expiredTitle,
    required this.expiredOn,
    required this.expiredContact,
    required this.similarExample,
    required this.similarTyped,
    required this.sampleVoter,
    required this.sampleRelative,
    required this.sampleBooth,
    required this.boothResults,
    required this.voted,
    required this.ownCount,
  });

  final AppLanguage language;

  /// "Hindi" / "Punjabi", for the English sentences that name the language.
  final String englishName;

  /// The language in its own script, for the toggles.
  final String nativeName;
  final SlipTexts slip;

  /// Labels of the optional columns (Vidhan Sabha files) when `app_config` has no row for them.
  final Map<String, String> extraLabels;

  /// Labels of the sample slip in the printer settings.
  final Map<String, String> sampleSlipLabels;

  // ---- Search screen

  /// "8,00,000 {voters} / Voters" in the header.
  final String voters;

  /// "12 {votersFound} / voters found".
  final String votersFound;

  /// "{assembly} 40 Amroha" in the header of a Vidhan Sabha file.
  final String assembly;

  /// "{ward} 28" in the header of a ward file.
  final String ward;

  /// Search box 1.
  final String hintName;

  /// Search box 2.
  final String hintDetail;

  /// Gender button.
  final String genderAll;

  /// Gender button, and the word stored in the `gender` column (GENDER in
  /// tools/languages.py must be the same: the filter compares them).
  final String genderMale;

  /// See [genderMale].
  final String genderFemale;

  /// Filter switch.
  final String hasPhone;

  /// "{page} 3 / 32,000" under the list.
  final String page;

  /// Title of the go-to-page dialog.
  final String pageNumber;

  // ---- Voter card

  /// "53 {years}".
  final String years;

  /// "{house}: 2".
  final String house;

  /// "{part} 1".
  final String part;

  /// "{serial} #1".
  final String serial;

  /// Label of a relative whose relation is not known.
  final String unknownRelation;

  // ---- Details screen

  /// Card title.
  final String groupVoter;

  /// Card title.
  final String groupAddress;

  /// Card title.
  final String groupBooth;

  // ---- Slip style toggle

  /// "With photo".
  final String styleWithPhoto;

  /// "Details only".
  final String styleDetailsOnly;

  // ---- Voice search

  /// Snack bar after silence.
  final String voiceNotHeard;

  /// Help dialog.
  final String voiceHelpTitle;

  /// Help dialog.
  final String voiceHelpTry;

  /// Help dialog.
  final String voiceFixMic;

  /// Help dialog.
  final String voiceFixOffline;

  /// Help dialog.
  final String voiceFixUpdate;

  /// Help dialog.
  final String voiceFixKeyboard;

  // ---- Block screens (phone time, end of the validity)
  final String autoTimeTitle;
  final String autoTimeText;
  final String clockTitle;
  final String clockText;
  final String expiredTitle;

  /// "{expiredOn} / Expired on: 31 Dec 2026".
  final String expiredOn;
  final String expiredContact;

  // ---- Printer settings

  /// Example of the similar-sounding names switch: found when typing [similarTyped].
  final String similarExample;
  final String similarTyped;

  /// Sample slip.
  final String sampleVoter;

  /// Sample slip (long on purpose: shows how a line wraps).
  final String sampleRelative;

  /// Sample slip.
  final String sampleBooth;

  // ---- Booth results

  /// Button and title.
  final String boothResults;

  /// "{voted} / Voted" above the total.
  final String voted;

  /// Note under the total.
  final String ownCount;
}

const hindiText = AppText(
  language: AppLanguage.hi,
  englishName: 'Hindi',
  nativeName: 'हिन्दी',
  slip: SlipTexts(
    title: 'मतदाता पर्ची',
    symbolCaption: 'चुनाव चिन्ह',
    noName: 'नाम उपलब्ध नहीं',
    greeting: 'नमस्ते 🙏 आपकी मतदाता पर्ची',
  ),
  extraLabels: {
    'ac_name': 'विधानसभा',
    'ps_address': 'मतदान केंद्र का पता',
    'ward_name': 'वार्ड',
    'post_office': 'डाकघर',
    'panchayat': 'पंचायत',
    'block': 'ब्लॉक',
    'deleted': 'हटाया गया',
  },
  sampleSlipLabels: {
    'serial_no': 'क्रम संख्या',
    'ward_no': 'वार्ड नं.',
    'voter_id': 'वोटर ID',
    'name_hi': 'नाम',
    'relative_name_hi': 'पिता/पति का नाम',
    'age': 'आयु',
    'gender_en': 'लिंग',
    'ps_no': 'बूथ नं.',
    'polling_station': 'मतदान केंद्र',
  },
  voters: 'मतदाता',
  votersFound: 'मतदाता मिले',
  assembly: 'विधानसभा',
  ward: 'वार्ड',
  hintName: 'नाम',
  hintDetail: 'मकान नं. / पिता का नाम',
  genderAll: 'सभी',
  genderMale: 'पुरुष',
  genderFemale: 'महिला',
  hasPhone: 'मोबाइल',
  page: 'पेज',
  pageNumber: 'पेज नंबर',
  years: 'वर्ष',
  house: 'मकान',
  part: 'भाग',
  serial: 'क्रम',
  unknownRelation: 'पिता/पति',
  groupVoter: 'मतदाता',
  groupAddress: 'पता',
  groupBooth: 'मतदान केंद्र',
  styleWithPhoto: 'फोटो सहित',
  styleDetailsOnly: 'बिना फोटो',
  voiceNotHeard: 'आवाज़ नहीं सुनी गई, फिर से बोलें',
  voiceHelpTitle: 'आवाज़ खोज नहीं चली',
  voiceHelpTry: 'इनमें से कोई एक करके देखें:',
  voiceFixMic: 'Google ऐप को माइक्रोफ़ोन की अनुमति दें',
  voiceFixOffline: 'ऑफ़लाइन हिंदी/English आवाज़ पैक डाउनलोड करें',
  voiceFixUpdate: 'Google ऐप अपडेट करें',
  voiceFixKeyboard: 'या कीबोर्ड का माइक इस्तेमाल करें',
  autoTimeTitle: 'Automatic date & time चालू करें',
  autoTimeText: 'ऐप चलाने के लिए फ़ोन की तारीख़ और समय अपने-आप सेट होना ज़रूरी है।',
  clockTitle: 'फ़ोन की तारीख़/समय ग़लत है',
  clockText: 'सही तारीख़ और समय सेट करें (Automatic date & time चालू करें)। आपका डेटा सुरक्षित है, समय सही होते ही ऐप अपने-आप खुल जाएगा।',
  expiredTitle: 'इस ऐप की वैधता समाप्त हो गई है',
  expiredOn: 'समाप्ति तिथि',
  expiredContact: 'अपने प्रदाता से संपर्क करें',
  similarExample: 'सुनिल',
  similarTyped: 'सुनील',
  sampleVoter: 'नमूना मतदाता',
  sampleRelative: 'नमूना रिश्तेदार जिनका नाम लंबा है',
  sampleBooth: 'राजकीय विद्यालय, सेक्टर 22',
  boothResults: 'बूथ परिणाम',
  voted: 'वोट दिए',
  ownCount: 'यह कार्यकर्ताओं की अपनी गिनती है, आधिकारिक परिणाम नहीं।',
);

const punjabiText = AppText(
  language: AppLanguage.pa,
  englishName: 'Punjabi',
  nativeName: 'ਪੰਜਾਬੀ',
  slip: SlipTexts(
    title: 'ਵੋਟਰ ਪਰਚੀ',
    symbolCaption: 'ਚੋਣ ਨਿਸ਼ਾਨ',
    noName: 'ਨਾਂ ਉਪਲਬਧ ਨਹੀਂ',
    greeting: 'ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ 🙏 ਤੁਹਾਡੀ ਵੋਟਰ ਪਰਚੀ',
  ),
  extraLabels: {
    'ac_name': 'ਵਿਧਾਨ ਸਭਾ',
    'ps_address': 'ਪੋਲਿੰਗ ਬੂਥ ਦਾ ਪਤਾ',
    'ward_name': 'ਵਾਰਡ',
    'post_office': 'ਡਾਕਘਰ',
    'panchayat': 'ਪੰਚਾਇਤ',
    'block': 'ਬਲਾਕ',
    'deleted': 'ਹਟਾਇਆ ਗਿਆ',
  },
  sampleSlipLabels: {
    'serial_no': 'ਲੜੀ ਨੰ.',
    'ward_no': 'ਵਾਰਡ ਨੰ.',
    'voter_id': 'ਵੋਟਰ ID',
    'name_hi': 'ਨਾਂ',
    'relative_name_hi': 'ਪਿਤਾ/ਪਤੀ ਦਾ ਨਾਂ',
    'age': 'ਉਮਰ',
    'gender_en': 'ਲਿੰਗ',
    'ps_no': 'ਬੂਥ ਨੰ.',
    'polling_station': 'ਪੋਲਿੰਗ ਬੂਥ',
  },
  voters: 'ਵੋਟਰ',
  votersFound: 'ਵੋਟਰ ਮਿਲੇ',
  assembly: 'ਵਿਧਾਨ ਸਭਾ',
  ward: 'ਵਾਰਡ',
  hintName: 'ਨਾਂ',
  hintDetail: 'ਮਕਾਨ ਨੰ. / ਪਿਤਾ ਦਾ ਨਾਂ',
  genderAll: 'ਸਾਰੇ',
  genderMale: 'ਪੁਰਸ਼',
  genderFemale: 'ਇਸਤਰੀ',
  hasPhone: 'ਮੋਬਾਈਲ',
  page: 'ਪੰਨਾ',
  pageNumber: 'ਪੰਨਾ ਨੰਬਰ',
  years: 'ਸਾਲ',
  house: 'ਮਕਾਨ',
  part: 'ਭਾਗ',
  serial: 'ਲੜੀ',
  unknownRelation: 'ਪਿਤਾ/ਪਤੀ',
  groupVoter: 'ਵੋਟਰ',
  groupAddress: 'ਪਤਾ',
  groupBooth: 'ਪੋਲਿੰਗ ਬੂਥ',
  styleWithPhoto: 'ਫੋਟੋ ਸਮੇਤ',
  styleDetailsOnly: 'ਬਿਨਾਂ ਫੋਟੋ',
  voiceNotHeard: 'ਆਵਾਜ਼ ਨਹੀਂ ਸੁਣੀ ਗਈ, ਦੁਬਾਰਾ ਬੋਲੋ',
  voiceHelpTitle: 'ਆਵਾਜ਼ ਖੋਜ ਨਹੀਂ ਚੱਲੀ',
  voiceHelpTry: 'ਇਨ੍ਹਾਂ ਵਿੱਚੋਂ ਕੋਈ ਇੱਕ ਕਰਕੇ ਵੇਖੋ:',
  voiceFixMic: 'Google ਐਪ ਨੂੰ ਮਾਈਕ੍ਰੋਫ਼ੋਨ ਦੀ ਇਜਾਜ਼ਤ ਦਿਓ',
  voiceFixOffline: 'ਔਫ਼ਲਾਈਨ ਪੰਜਾਬੀ/English ਆਵਾਜ਼ ਪੈਕ ਡਾਊਨਲੋਡ ਕਰੋ',
  voiceFixUpdate: 'Google ਐਪ ਅੱਪਡੇਟ ਕਰੋ',
  voiceFixKeyboard: 'ਜਾਂ ਕੀਬੋਰਡ ਦਾ ਮਾਈਕ ਵਰਤੋ',
  autoTimeTitle: 'Automatic date & time ਚਾਲੂ ਕਰੋ',
  autoTimeText: 'ਐਪ ਚਲਾਉਣ ਲਈ ਫ਼ੋਨ ਦੀ ਤਾਰੀਖ਼ ਅਤੇ ਸਮਾਂ ਆਪਣੇ-ਆਪ ਸੈੱਟ ਹੋਣਾ ਜ਼ਰੂਰੀ ਹੈ।',
  clockTitle: 'ਫ਼ੋਨ ਦੀ ਤਾਰੀਖ਼/ਸਮਾਂ ਗ਼ਲਤ ਹੈ',
  clockText: 'ਸਹੀ ਤਾਰੀਖ਼ ਅਤੇ ਸਮਾਂ ਸੈੱਟ ਕਰੋ (Automatic date & time ਚਾਲੂ ਕਰੋ)। ਤੁਹਾਡਾ ਡਾਟਾ ਸੁਰੱਖਿਅਤ ਹੈ, ਸਮਾਂ ਸਹੀ ਹੁੰਦੇ ਹੀ ਐਪ ਆਪਣੇ-ਆਪ ਖੁੱਲ੍ਹ ਜਾਵੇਗੀ।',
  expiredTitle: 'ਇਸ ਐਪ ਦੀ ਮਿਆਦ ਖ਼ਤਮ ਹੋ ਗਈ ਹੈ',
  expiredOn: 'ਮਿਆਦ ਖ਼ਤਮ ਹੋਣ ਦੀ ਤਾਰੀਖ਼',
  expiredContact: 'ਆਪਣੇ ਪ੍ਰਦਾਤਾ ਨਾਲ ਸੰਪਰਕ ਕਰੋ',
  similarExample: 'ਸੁਨਿਲ',
  similarTyped: 'ਸੁਨੀਲ',
  sampleVoter: 'ਨਮੂਨਾ ਵੋਟਰ',
  sampleRelative: 'ਨਮੂਨਾ ਰਿਸ਼ਤੇਦਾਰ ਜਿਸਦਾ ਨਾਂ ਲੰਬਾ ਹੈ',
  sampleBooth: 'ਸਰਕਾਰੀ ਸਕੂਲ, ਸੈਕਟਰ 22',
  boothResults: 'ਬੂਥ ਨਤੀਜੇ',
  voted: 'ਵੋਟਾਂ ਪਈਆਂ',
  ownCount: 'ਇਹ ਵਰਕਰਾਂ ਦੀ ਆਪਣੀ ਗਿਣਤੀ ਹੈ, ਅਧਿਕਾਰਤ ਨਤੀਜਾ ਨਹੀਂ।',
);
