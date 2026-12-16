(function () {
  "use strict";

  const forms = {
    next: ["私が次の停留所で降りる", "I’m getting off at the next stop.", "我在下一站下车。", "我在下一站下車。", "wǒ zài xià yī zhàn xià chē"],
    later: ["私が次の次の停留所で降りる", "I’m getting off at the stop after next.", "我在下下站下车。", "我在下下站下車。", "wǒ zài xià xià zhàn xià chē"],
    notifyNext: ["私が次で降りるので教えてほしい", "Please let me know when we reach the next stop. I’m getting off there.", "到下一站请提醒我，我要下车。", "到下一站請提醒我，我要下車。", "dào xià yī zhàn qǐng tí xǐng wǒ, wǒ yào xià chē"],
    notifyLater: ["私が次の次で降りるので教えてほしい", "Please let me know when we reach the stop after next. I’m getting off there.", "到下下站请提醒我，我要下车。", "到下下站請提醒我，我要下車。", "dào xià xià zhàn qǐng tí xǐng wǒ, wǒ yào xià chē"],
    share: ["2人で1つを共有する", "One for two people to share, not one each.", "两个人共用一个，不是一人一个。", "兩個人共用一個，不是一人一個。", "liǎng ge rén gòng yòng yī ge, bù shì yī rén yī ge"],
    each: ["2人に1つずつ、計2つ", "Two in total, one for each person.", "一共两个，两个人一人一个。", "一共兩個，兩個人一人一個。", "yī gòng liǎng ge, liǎng ge rén yī rén yī ge"],
    total: ["計2つだが、2人に1つずつではない", "Two in total, but the two people don’t get one each.", "一共两个，但不是两个人各一个。", "一共兩個，但不是兩個人各一個。", "yī gòng liǎng ge, dàn bù shì liǎng ge rén gè yī ge"],
    decline: ["お礼を言って、今回は断る", "Thanks for inviting me, but I’ll pass this time.", "谢谢你邀请我，不过这次我就不去了。", "謝謝你邀請我，不過這次我就不去了。", "xiè xie nǐ yāo qǐng wǒ, bù guò zhè cì wǒ jiù bù qù le"],
    defer: ["お礼を言って、返事を保留する", "Thanks for inviting me. I haven’t decided yet.", "谢谢你邀请我，我还没决定。", "謝謝你邀請我，我還沒決定。", "xiè xie nǐ yāo qǐng wǒ, wǒ hái méi jué dìng"]
  };

  function meaning(source, language, target) {
    const phrase = source.normalize("NFC").replace(/[０-９]/gu, digit =>
      String.fromCharCode(digit.charCodeAt(0) - 0xfee0)).trim().replace(/[。.!！]$/u, "");
    const compact = phrase.replace(/[\s、，,]/gu, "");
    function ask(topic, prompt, keys = []) {
      const column = { en: 1, zh: 2, traditional: 3 }[language];
      const options = keys.map(key => {
        const entry = forms[key];
        return { label: entry[0], text: entry[column], reading: language === "en" ? null : entry[4] };
      });
      return { topic, prompt, options };
    }

    const beforeStop = /(?:[一二三123]駅(?:手)?前|(?:ひと|ふた|[一二12])つ(?:手)?前の(?:駅|バス停|停留所))/u.test(compact);
    const stopLocation = beforeStop || /(?:次(?:の次)?(?:の)?(?:駅|バス停|停留所)|次(?:で|は|じゃ|を|の次|では|じゃなく|です|になります)|(?:[一二三123]|ひと|ふた|みっ)(?:つ(?:先|目)|駅(?:先|目|後|で))|あと[一二三123]駅)/u.test(compact);
    const station = stopLocation && /(?:降り|降ろし|下車|でおります|停車)/u.test(compact.replace(/(?:雨|雪|ひょう|霰)[がもは]降り/gu, ""));
    const people = /(?:[一二三四五六七八九十何\d]人|ふたり|ひとり|全員分|一名ずつ|各自|それぞれ)/u.test(compact);
    const number = people && /(?:ずつ|づつ|ごと|共有|分け|個|枚|皿|[一二三123]本|[一二三123]回|[一二三123]つ|ひとつ|ふたつ|一人分)/u.test(compact);
    const encouragement = /遠慮(?:なく|せず|しな(?:い|くて))/u.test(compact);
    const restriction = !encouragement && /(?:ご?遠慮(?:ください|下さい|願います)|禁止(?:です)?|ないで(?:ください|下さい))$/u.test(compact);
    const invite = !restriction && /(?:誘い|誘って|招待|食事|参加|遠慮|辞退)/u.test(compact) &&
      /(?:遠慮|辞退|断り|断る|見送り|見送る|保留|しないでお|行け(?:な|ません|ず)|行かない|やめてお|パス(?:し|です|$)|欠席|考えさせて|参加(?:しません|できな|できません))/u.test(compact);
    if ([station, number, invite].filter(Boolean).length > 1) {
      return ask("mixed", "複数の条件があります。短い文に分け、行き先や数、断り方を確認してください。");
    }
    if (station) {
      if (beforeStop) return ask("stop", "どの駅や停留所を基準に、いくつ手前で降りるか確認してください。");
      const simple = /^(?:私(?:は|が))?(?:次(?:(?:ではなく|じゃなく)て?その次|の次)?(?:の(?:バス停|停留所|駅))?|(?:あと)?[一二12](?:つ(?:先|目)の(?:バス停|停留所|駅)|駅(?:先|目)?))で(?:降り(?:ます|る予定です)|おります|下車します|降りたいのですが着いたら教えて(?:もらえ|いただけ)ますか[？?]?)$/u.test(compact);
      const options = !simple ? [] : compact.includes("教えて") ? ["notifyNext", "notifyLater"] : ["next", "later"];
      return ask("stop", "「次」と「次の次」で降りる場所が変わります。誰がどこで降りるか確認してください。", options);
    }
    if (number) {
      const units = compact.replace(/二人|ふたり/gu, "2人").replace(/一人|ひとり/gu, "1人")
        .replace(/一つ|ひとつ|[一1]個/gu, "1つ").replace(/二つ|ふたつ|[二2]個/gu, "2つ")
        .replace(/じゃありません$/u, "ではありません");
      const total = /^(?:全部で|合計)2つです[。.]?2人に1つずつではありません$/u.test(units);
      const share = /^2人で1つです(?:[。.]?1人に?1つ(?:ずつ)?ではありません)?$|^2人に1つずつです$/u.test(units);
      const options = total ? ["total", "each"] : share ? ["share", "each"] : [];
      return ask("amount", "合計の数と、1人あたりの数を確認してください。否定の対象にも注意してください。", options);
    }
    if (invite) {
      if (encouragement) return ask("invitation", "相手に気兼ねなく行動してほしい、という意味が伝わるか確認してください。");
      const simple = /^(?:誘ってくれてありがとう|お誘いありがとうございます|ご招待ありがとうございます)[。.!！]?(?:でも)?今回は(?:遠慮(?:し(?:ておき)?ます|させていただきます)|参加を見送ります|辞退します|返事を保留します|参加できません|やめておきます)$/u.test(compact);
      if (/話(?:題)?(?:は|を)/u.test(compact)) {
        return ask("invitation", "誘いを断るのか、話題を変えたいのか、相手に勧めているのか確認してください。");
      }
      return ask("invitation", "今回と次回を区別し、断るのか、返事を保留するのか確認してください。", simple ? ["decline", "defer"] : []);
    }
    if (/(?:明後日|あさって)/u.test(compact) &&
        !(language === "en" ? /\bday after tomorrow\b/iu : /[后後]天/u).test(target)) {
      return ask("date", "「あさって」が訳に入っているか確認してください。日付でも伝えられます。");
    }
    const negative = /(?:行けません|行きません|行けない|参加しません|参加できません|参加できない|来られません|来られない|できません|できない)$/u.test(compact);
    if (restriction || negative) {
      const preserved = language === "en"
        ? /\b(?:no|not|never|cannot|unable|impossible|unavailable|forbidden|prohibited|refrain|avoid|banned)\b|n[’']t\b/iu
        : /不|别|別|勿|没|沒|禁止|严禁|嚴禁|无法|無法|谢绝|謝絕|请免|請免|避免/u;
      if (!preserved.test(target)) {
        return ask("negation", restriction
          ? "禁止や「しないでほしい」という意味が、反対に伝わっていないか確認してください。"
          : "「しない」「できない」という否定が訳に残っているか確認してください。");
      }
    }
    if (/ではなく/u.test(compact) && /(?:行き|渡[しすせ]|連絡|返し|提出)/u.test(compact) &&
        !(language === "en" ? /\b(?:not|instead|rather than|never)\b|n[’']t\b/iu : /不|别|別|而非|没|沒/u).test(target)) {
      return ask("direction", "否定した方ではなく、意図した行き先や相手、日時が伝わるか確認してください。");
    }
    return { topic: null, prompt: null, options: [] };
  }

  const contexts = {
    "空": [
      [/(?:有|没|沒|腾|騰|抽|得|留)空(?!气|氣|调|調|间|間)|空(?:位|出|闲|閒|档|檔|房间|房間|座|白)/u, "kòng"],
      [/(?:天|航|真|高|上|太)空|空(?:气|氣|调|調|中|手|间|間|箱|瓶|的|运|運)/u, "kōng"]
    ],
    "得": [
      [/[舍捨]不?得|(?:怪|巴|使|顾|顧)不得|(?:觉|覺|记|記|懂|值)得/u, "de"],
      [/(?:写|寫|说|說|讲|講|看|听|聽|做|画|畫|跑|走|玩|吃|睡|读|讀|唱|打|学|學|来|來|过|過|相处|相處)得(?:很|非常|太|真|比|好|快|清|慢|早|晚|不|稍|再|更|怎)/u, "de"],
      [/(?:获|獲|取|所|赢|贏|难|難)得|不得(?:不|了|擅自)|得(?:分(?!头|頭)|到(?:了|过|過|的|一|许|許|同意|许可|許可|帮助|幫助|$)|奖|獎|意|失)/u, "dé"],
      [/得(?:把|等|先|去|走|赶|趕|带|帶|交|买|買|换|換|坐|付|回|找|再|要|准备|準備|出|办|辦|上|下|请|請|提|用|留|在|到达|到達|排|拿|穿|做|说|說|问|問|读|讀|打|转|轉|跟|帮|幫|看|还|還|学|學|订|訂)/u, "děi"]
    ],
    "还還": [
      [/(?:歸|归|交|偿|償|返|奉|借|退)[还還]|[还還](?:书|書|款|钱|錢|债|債|车|車|钥匙|鑰匙|房卡|護照|护照|雨伞|雨傘)/u, "huán"],
      [/[把将將].{1,12}[还還][给給](?:同学|同學|朋友|老师|老師|学校|學校|前台|图书馆|圖書館|店主|司机|司機)(?:了|吧|吗|嗎|$)/u, "huán"],
      [/(?:^|请|請|麻烦|麻煩|直接|記得|记得|尽快|盡快|[把将將].{1,12})[还還][给給](?:我|他|她|你|您|对方|對方)(?:们|們)?(?:吧|了|吗|嗎|$)/u, "huán"],
      [/[还還](?:没|沒|是|想|在|要|能|有|可以|剩|不|好|得|会|會|需要|差|挺|比较|比較|多|小|早|来|來|去|吃|带|帶|找|住|再|等|看|算|行|打|真|[给給](?:我|他|她|你|您)(?:们|們)?(?:打|发|發|买|買|送|写|寫|留))/u, "hái"]
    ],
    "种種": [
      [/[这這那哪每一二三四五六七八九十两兩各几幾多品][种種]|[种種](?:子|类|類|族|种|種)/u, "zhǒng"],
      [/[种種](?:树|樹|植|草|菜|地|田|花|水稻|了|在)|栽[种種]/u, "zhòng"]
    ],
    "只": [
      [/(?:[一二三四五六七八九十两兩几幾每这這那哪多少双雙零半百千]只(?:[黑白灰黄黃棕花大小]{0,2}(?:猫|貓|狗|鸟|鳥|鱼|魚|鸡|雞|兔|羊|熊|动物|動物)|鞋|手套|手|眼|杯|盒|包|箱)|船只(?:$|数量|數量|停泊))/u, "zhī"],
      [/只(?:要|有|想|需|看|买|買|能|是|带|帶|付|剩|做|好|会|會|参|參|打|用|住|旁|换|換|收|点|點|借|去|让|讓|坐|可以|订|訂|说|說|把|确认|確認|吃|给|給|差|拿|问|問|卖|賣)/u, "zhǐ"]
    ],
    "隻": [[/隻/u, "zhī"]],
    "假": [
      [/假(?:如|装|裝|设|設|冒|话|話|象|钞|鈔|货|貨|票|名|发|髮)/u, "jiǎ"],
      [/(?:请|請|暑|寒|休|放|病|事|年|长|長|短|度|公|产|產|婚|调|調|补|補|例|销|銷)假|(?:请|請|休|放|批|多请|多請|给|給).{0,5}(?:天|周|週|月|小时|小時)假|假(?:期|日|条|條)/u, "jià"],
      [/(?:真|作|是)假|假的/u, "jiǎ"]
    ],
    "行": [
      [/(?:[这這那]一?|几|幾|另|每|首|[上下]一|第[一二三四五六七八九十两兩])行(?:字|的|是|怎[么麼]|写|寫|填|有|$)|[一二三四五六七八九十两兩]行字|[银銀]行|同行相忌|行(?:业|業|家|号|號|列|长|長)|(?:商|车|車|药|藥|票)行$/u, "háng"],
      [/(?:不|可|也|执|執|进|進|实|實|旅|步|骑|騎|飞|飛|运|運|出|航|通|还|還|都|上|下|平|才|就|真)行|一行人|(?:一起|结伴|結伴)同行|^行(?:$|了|吗|嗎|不|吧)|行(?:李|程|走|人|驶|駛|为|為|动|動|政|车|車)/u, "xíng"]
    ],
    "重": [
      [/重(?:新|复|複|来|來|做|试|試|开|開|写|寫|说|說|播|发|發|建|逢|庆|慶|置|返|考|选|選|排|启|啟|订|訂|温|溫|办|辦|印|组|組|登)|重[读讀]一(?:遍|次)/u, "chóng"],
      [/(?:很|太|有多|多|有点|有點|更|最|超|比|体|體|称|稱|严|嚴|尊|较|較|贵|貴)重|重(?:要|量|心|点|點|的|不重|得|大|吗|嗎)/u, "zhòng"]
    ],
    "舍": [[/(?:校|宿|房|公|寝|寢)舍/u, "shè"], [/舍(?:不|得|弃|身|去)|割舍/u, "shě"]],
    "捨": [[/捨/u, "shě"]],
    "处處": [
      [/[处處](?:理|置|罚|罰|分|于|於|境|事|方|决|決|死)|相[处處]/u, "chǔ"],
      [/(?:票|服务|服務|询问|詢問|问讯|問訊|办事|辦事|出口|入境|登记|登記|接待|掛號|挂号|存放|领取|領取|招领|招領|咨询|諮詢|好|住|到|此|别|別|远|遠|去|附|各|任)[处處]|[处處](?:所|长|長)/u, "chù"]
    ],
    "长長": [
      [/(?:成|生|增|校|班|市|部|队|隊|家|所|馆|館|店|站|机|機|组|組|厂|廠|学|學|銀行行|银行行)[长長]|[长長](?:大(?!衣|桥|橋)|高|辈|輩|者|得|出)/u, "zhǎng"],
      [/(?:多|很|全|太|最|延|加|比|时|時|漫|较|較|擅|经|經|一|短)[长長]|[长長](?:度|期|途|路|时|時|假|江|城|线|線|发|髮|短|裙|裤|褲|久|达|達|远|遠|沙|的|大衣|外套|袖|廊)/u, "cháng"]
    ],
    "为為": [
      [/(?:认|認|以|成|合|并|併|作|分|改|称|稱|名|转|轉|设|設|视|視|行|换|換)[为為]|合.{1,2}[为為]一/u, "wéi"],
      [/(?:因|专门|專門)[为為]|[为為](?:什|何|了|你|我|您|他|她|大家|同学|同學|学生|學生|谁|誰)/u, "wèi"]
    ],
    "車车": [[/象棋.{0,3}[车車]|[車车][马馬]炮/u, "jū"],
      [/(?:班|公|公交|租|巴士|计程|計程|火|单|單|小|列|电|電|开|開|汽|搭|坐|骑|騎|乘|上|下|停|换|換|转|轉|地铁|地鐵|叫|等|这|這|辆|輛|趕|赶|无轨|無軌|末|早|首|客|快|慢|专|專|打|还|還|倒|洗|行|缆|纜|卡|推)[車车]|[车車](?:站|票|费|費|厢|廂|程|牌|门|門|次|子|队|隊|道|上|里|裡|到|库|庫|开|開|轮|輪|辆|輛)/u, "chē"]],
    "吗嗎": [[/[吗嗎]$/u, "ma"]],
    "换換": [[/[换換]/u, "huàn"]]
  };

  const phrases = {
    "数數": [
      [/[数數](?:一下|一遍|到[一二三四五六七八九十]|钱|錢|人头|人頭|清|不清|不完|一[个個][个個])/u, "shǔ"],
      [/(?:大多|人|次|总|總|少|多|分|人头|人頭)[数數]|[数數](?:学|學|字|量|据|據|目|码|碼|额|額|值)/u, "shù"]
    ],
    "地": [
      [/地(?:址|图|圖|点|點|铁|鐵|方|区|區|名|板|下|球|面|道|段|理)|目的地|当地|當地|[场場]地/u, "dì"],
      [/(?:慢慢|悄悄|认真|認真|顺利|順利|安静|安靜|高兴|高興|特别|特別)地/u, "de"]
    ],
    "乐樂": [
      [/音[乐樂]|[乐樂](?:器|队|隊|团|團|曲|谱|譜|手|章|坛|壇|迷|声|聲|理|院)/u, "yuè"],
      [/(?:快|娱|娛|可|游|遊|欢|歡)[乐樂]|[乐樂](?:趣|意|观|觀|园|園|于|於)/u, "lè"]
    ],
    "便": [[/(?<!方)便宜(?!行事|之计|之計)/u, "pián"], [/方便|便利|随便|隨便|便当|便當/u, "biàn"]],
    "宜": [[/(?<!方)便宜(?!行事|之计|之計)/u, "yi"]],
    "调調": [
      [/空[调調]|[调調](?:整|低|高|节|節|味|大|小|慢|快|温|溫|试|試|解|音|好)/u, "tiáo"],
      [/[调調](?:查|动|動|研|换|換)|(?:音|语|語|声|聲|强|強)[调調]/u, "diào"]
    ],
    "差": [[/出差(?!错|錯|距|异|異)/u, "chāi"], [/(?:时|時|温|溫|相|误|誤)差|差(?:距|别|別|异|異|额|額|错|錯)/u, "chā"], [/差不多|很差|太差/u, "chà"]],
    "着著": [
      [/著(?:名|作|称|稱|书|書)|(?:显|顯)著/u, "zhù"],
      [/[着著](?:陆|陸|装|裝|重|手|眼|想|實|实)|(?:穿|衣)[着著](?:要求|打扮)/u, "zhuó"],
      [/[着著](?:急|火|凉|涼|迷)|(?:睡|找不|睡不|点不|點不|赶不|趕不)[着著]/u, "zháo"],
      [/(?:拿|看|带|帶|开|開|空|等|站|坐|走|穿|跟|躺|意味|写|寫)[着著]/u, "zhe"]
    ],
    "要": [[/(?<!主|需|不|还|還)要求(?!助|职|職|医|醫|救)/u, "yāo"]],
    "好": [[/[爱愛]好(?:$|是|者|有|和|音乐|音樂|运动|運動|读书|讀書)|喜好$|好奇(?!怪|妙)/u, "hào"]],
    "教": [[/(?<![宗家文])教(?:我|你|他|她|您|大伙|大家|小孩|孩子|中[文语語]|[日英汉漢粤粵][文语語])/u, "jiāo"]],
    "的": [[/目的地|(?:主要|此次|这次|這次|旅行的|出行的)目的(?:是|$)/u, "dì"]],
    "系": [[/系(?:好)?(?:安全带|安全帶|鞋带|鞋帶|领带|領帶)/u, "jì"]],
    "会會": [[/[会會][计計](?:师|師|学|學|课|課|专业|專業|系|证|證|事务所|事務所|$)/u, "kuài"]],
    "量": [[/(?:测|測)量|量(?:体温|體溫|尺寸|身高|体重|體重|血压|血壓|一下(?:体温|體溫|身高))/u, "liáng"]],
    "发髮": [[/[头頭][发髮](?!票)/u, "fa"], [/[理短长長][发髮](?!票)/u, "fà"]],
    "都": [[/首都|都市(?:区|區|圈|生活)|京都(?:市|站|府|大学|大學)/u, "dū"]]
  };

  const rules = new Map();
  for (const [letters, patterns] of Object.entries(contexts)) {
    for (const letter of letters) rules.set(letter, patterns);
  }
  const specific = new Map();
  for (const [letters, patterns] of Object.entries(phrases)) {
    for (const letter of letters) specific.set(letter, patterns);
  }

  function sound(clause, index, original) {
    if ((clause[index] === "数" || clause[index] === "數") &&
        ((clause[index + 1] === "一" && clause[index + 2] === clause[index]) ||
         (clause[index - 1] === "一" && clause[index - 2] === clause[index]))) return "shǔ";
    if (clause[index] === "分" && clause[index - 1] === "部" && original === "fēn") return "fen";
    if ((clause[index] === "谢" || clause[index] === "謝") && clause[index] === clause[index - 1] &&
        (index === 1 || clause[index - 2] === "很") && clause[index] !== clause[index + 1]) return "xie";
    const dictionary = rules.has(clause[index]) ? rules : specific;
    const patterns = dictionary.get(clause[index]);
    if (!patterns) return;
    const start = Math.max(0, index - 15);
    const nearby = clause.slice(start, index + 16).map((letter, offset) =>
      start + offset !== index && dictionary.get(letter) === patterns ? "□" : letter).join("");
    for (const [pattern, syllable] of patterns) {
      if (pattern.test(nearby)) return syllable;
    }
    return dictionary === rules ? null : undefined;
  }

  function analyze(text, original) {
    const source = text.normalize("NFC");
    const latin = original.normalize("NFC").toLowerCase();
    const tokens = latin.match(/\p{Letter}+/gu) || [];
    const characters = Array.from(source).filter(char => /\p{Script=Han}/u.test(char));
    const unaligned = {
      reading: { text: null, changes: 0, uncertain: [] }, original: [], proposed: []
    };
    if (characters.length === 0 || source.length > 512 || latin.length > 4096 ||
        /[^\p{Script=Han}\p{Punctuation}\s]/u.test(source) ||
        /[^\p{Script=Latin}\p{Punctuation}\s]/u.test(latin) ||
        characters.length !== tokens.length ||
        tokens.some(token => !/^[a-züāáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜńňǹḿê]{1,7}$/u.test(token) ||
          !/^(?:[nm]g?|r|(?:[zcs]h|[bpmfdtnlgkhjqxrzcswy])?[aeiou]+(?:ng|n|r)?)$/u.test(token.normalize("NFD").replace(/\p{Mark}/gu, "")))) {
      return unaligned;
    }

    const proposed = [];
    const unknown = new Set();
    let changes = 0;
    for (const match of source.matchAll(/\p{Script=Han}+/gu)) {
      const clause = Array.from(match[0]);
      for (const [index, han] of clause.entries()) {
        const current = tokens[proposed.length];
        const expected = sound(clause, index, current);
        if (expected === null) unknown.add(han);
        if (expected && current !== expected) changes++;
        proposed.push(expected === undefined ? current : expected);
      }
    }
    let cursor = 0;
    const corrected = unknown.size ? null : latin.replace(/\p{Letter}+/gu, () => proposed[cursor++]);
    return { reading: { text: corrected, changes, uncertain: [...unknown] }, original: tokens, proposed };
  }

  function review(source, language, target, original) {
    if (typeof source !== "string" || !source.trim() || source.length > 512 ||
        !["en", "zh", "traditional"].includes(language) ||
        typeof target !== "string" || !target.trim() || target.length > 2048 ||
        typeof original !== "string" || original.length > 4096) throw new Error("Invalid offline review");
    const decision = meaning(source, language, target);
    const reading = language === "en" ? null : analyze(target, original).reading;
    return JSON.stringify({ ...decision, reading });
  }

  function probe(text, original, hanIndex) {
    if (typeof text !== "string" || text.length > 512 || typeof original !== "string" || original.length > 4096 ||
        !Number.isInteger(hanIndex) || hanIndex < 0) throw new Error("Invalid syllable");
    const result = analyze(text, original);
    return JSON.stringify({
      original: result.original[hanIndex] ?? null,
      proposed: result.reading.text ? result.proposed[hanIndex] ?? null : null
    });
  }

  return Object.freeze({ review, probe });
})()
