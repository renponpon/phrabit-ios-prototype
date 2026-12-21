(function (base) {
  "use strict";

  const traditional = {
    这: "這", 个: "個", 两: "兩", 总: "總", 计: "計", 给: "給", 张: "張", 会: "會", 车: "車",
    过: "過", 请: "請", 时: "時", 谢: "謝", 饭: "飯", 参: "參", 复: "覆", 迟: "遲",
    还: "還", 们: "們", 说: "說", 话: "話", 决: "決", 没: "沒", 组: "組", 图: "圖", 盘: "盤",
    伞: "傘", 点: "點", 后: "後", 别: "別", 暂: "暫", 缓: "緩", 无: "無",
    划: "劃", 预: "預", 诉: "訴", 里: "裡", 严: "嚴", 应: "應", 来: "來", 让: "讓", 绝: "絕",
    吗: "嗎", 气: "氣", 尽: "盡", 随: "隨", 谈: "談", 现: "現", 许: "許", 办: "辦",
    妈: "媽", 学: "學", 机: "機", 场: "場", 医: "醫", 园: "園", 书: "書", 馆: "館", 门: "門",
    亲: "親", 从: "從", 带: "帶", 载: "載", 师: "師", 楼: "樓", 单: "單", 开: "開",
    达: "達", 离: "離", 发: "發", 进: "進", 电: "電", 东: "東", 台: "臺",
    动: "動", 艺: "藝", 码: "碼", 头: "頭", 儿: "兒", 双: "雙", 导: "導",
    览: "覽", 见: "見", 岛: "島", 桥: "橋", 数: "數", 么: "麼", 议: "議", 喷: "噴", 样: "樣"
  };
  const simplified = Object.fromEntries(Object.entries(traditional).map(([plain, variant]) => [variant, plain]));
  const clear = { topic: null, prompt: null, options: [] };

  function ask(topic, prompt, choice) {
    return { topic, prompt, options: choice ? [choice] : [] };
  }

  function choices(language) {
    return (label, english, chinese, reading) => ({
      label,
      text: language === "en" ? english : language === "traditional"
        ? chinese.replace(/\p{Script=Han}/gu, letter => traditional[letter] || letter) : chinese,
      reading: language === "en" ? null : reading
    });
  }

  function contrast(text, english) {
    const marker = (english ? /\b(?:not|rather than|instead of|cannot)\b|n't\b/u : /不是|而非|并非|不能|不要|不在|不去|别/u).exec(text);
    if (!marker) return null;
    const before = text.slice(0, marker.index);
    const rest = text.slice(marker.index + marker[0].length);
    const split = rest.search(english ? /[,;]|\bbut\b|\.\s/u : /[,，。；]|而是|但是/u);
    return split < 0 ? { yes: before, no: rest } : { yes: before + "|" + rest.slice(split), no: rest.slice(0, split) };
  }

  function ticketUse(phrase, text, english, offer) {
    const use = /^(?:この(?:券|チケット)は)?(1人で2回|2人で1回ずつ|1人(?:につき|あたり|当たり)2回(?:まで)?)(?:(?:では|じゃ)なくて?(1人で2回|2人で1回ずつ))?使えます$/u.exec(phrase);
    if (!use) return;
    const [, first, second] = use;
    const single = "1人で2回";
    const shared = "2人で1回ずつ";
    if (second && (first === second || ![single, shared].includes(first))) return;
    const parts = contrast(text, english);
    function matches(fragment, kind) {
      if (english) {
        const twice = /\b(?:twice|(?:two|2) times)\b/u.test(fragment);
        const per = /\b(?:per (?:person|user)|each|every(?:one)?|twice a person)\b/u.test(fragment);
        if (kind === shared) return !twice && /\b(?:two|2) people\b/u.test(fragment) &&
          /\bonce\b/u.test(fragment) && /\beach\b/u.test(fragment);
        return twice && (kind === single ? !per && /\b(?:one|1|the same) (?:person|user)\b/u.test(fragment) : per &&
          (!kind.endsWith("まで") || /\b(?:up to|at most|maximum|limit)\b/u.test(fragment)));
      }
      if (kind === shared) return /[两二2]个?人.{0,6}(?:各|每人|一人).{0,4}[一1]次/u.test(fragment);
      return /[两二2]次/u.test(fragment) && (kind === single
        ? /[一1]个?人/u.test(fragment) && !/各|每|一人[两二2]次/u.test(fragment)
        : /每个?人/u.test(fragment) && (!kind.endsWith("まで") || /最多|限|至多/u.test(fragment)));
    }
    if (second ? parts && matches(parts.no, first) && matches(parts.yes, second) : !parts && matches(text, first)) return clear;
    const prompt = "1人が2回、2人が1回ずつ、1人につき2回は別の条件です。使える人数と回数を確認してください。";
    if (!phrase.startsWith("この")) return ask("amount", prompt);
    if (first !== single && first !== shared) {
      const limit = first.endsWith("まで");
      return ask("amount", prompt, offer("1人につき2回" + (limit ? "まで" : ""),
        "Each person can use this ticket " + (limit ? "up to " : "") + "twice.",
        "这张票每人" + (limit ? "最多" : "") + "可以用两次。",
        "zhè zhāng piào měi rén " + (limit ? "zuì duō " : "") + "kě yǐ yòng liǎng cì"));
    }
    const oneUser = { label: "1人が2回", yes: "One person can use this ticket twice", no: "one person twice",
      han: "一个人用两次", sound: "yī ge rén yòng liǎng cì" };
    const twoUsers = { label: "2人が1回ずつ", yes: "Two people can each use this ticket once", no: "two people once each",
      han: "两个人各用一次", sound: "liǎng ge rén gè yòng yī cì" };
    const selected = (second || first) === single ? oneUser : twoUsers;
    const excluded = first === single ? oneUser : twoUsers;
    return ask("amount", prompt, offer(selected.label + (second ? "（" + excluded.label + "ではない）" : ""),
      selected.yes + (second ? ", not " + excluded.no : "") + ".",
      "这张票可以由" + selected.han + (second ? "，但不能由" + excluded.han : "") + "。",
      "zhè zhāng piào kě yǐ yóu " + selected.sound + (second ? "，dàn bù néng yóu " + excluded.sound : "")));
  }

  function handout(phrase, offer) {
    const order = /^([23])人に(合わせて1[枚個つ]|1[枚個つ]ずつ)(?:(?:では|じゃ)なくて?\1人に(合わせて1[枚個つ]|1[枚個つ]ずつ))?渡します$/u.exec(phrase);
    if (!order) return;
    const [, people, first, second] = order;
    const unit = first.match(/[枚個つ]/u)[0];
    if (second && (first === second || !second.includes(unit))) return;
    const each = (second || first).endsWith("ずつ");
    const [number, han, syllable] = people === "2" ? ["two", "两", "liǎng"] : ["three", "三", "sān"];
    const [counter, sound] = unit === "枚" ? ["张", "zhāng"] : ["个", "ge"];
    const label = people + "人に" + (each ? "1" + unit + "ずつ" : "合計1" + unit) + "渡す";
    return offer(label,
      "I’ll give the " + number + " people one " + (each ? "each" : "in total") +
        (second ? each ? ", not one in total" : ", not one each" : "") + ".",
      "我会给" + han + "个人" + (each ? "各" : "总共") + "一" + counter +
        (second ? "，而不是" + (each ? han + "个人总共" : "每人") + "一" + counter : "") + "。",
      "wǒ huì gěi " + syllable + " ge rén " + (each ? "gè" : "zǒng gòng") + " yī " + sound +
        (second ? "，ér bù shì " + (each ? syllable + " ge rén zǒng gòng" : "měi rén") + " yī " + sound : ""));
  }

  function amount(phrase, text, english, offer, previous) {
    if (!english && /^1人分だけ辛くしないでください$/u.test(phrase) &&
        /^请?只把[一1]人份做成不辣的[。！!]?$/u.test(text)) return clear;
    const use = ticketUse(phrase, text, english, offer);
    if (use) return use;
    const parts = contrast(text, english);
    const per = english ? /\b(?:each|per person|apiece|every person)\b/u : /每个?人|各|一人一|每位/u;
    const pair = english ? /\b(?:(?:two|2)(?: people| of us| of them)?|both|pair)\b/u : /[两二2]个?人|两位/u;
    const group = english ? /\b(?:everyone|everybody|the whole group|all of us)\b/u : /所有人|全体|大家/u;
    const solo = english ? /\b(?:one|1) person\b/u : /[一1]个?人份/u;
    const two = english ? /\b(?:two|2)\b/u : /[二两2]个/u;
    if (/^2[個つ].{0,10}(?:1人分|全員分)/u.test(phrase) && parts && two.test(text)) {
      const all = phrase.lastIndexOf("全員分") > phrase.lastIndexOf("1人分");
      if (group.test(all ? parts.yes : parts.no) && solo.test(all ? parts.no : parts.yes)) return clear;
    }
    const count = /(?:^|[^\d])([123])人/u.exec(phrase);
    const people = count && count[1];
    const mentioned = people === "3" ? (english ? /\b(?:three|3)\b/u : /[三3]个?人/u) : pair;
    const counter = /(?:^|[^\d])1([枚個つ皿本])/u.exec(phrase)?.[1];
    const classifiers = { 枚: /[一1]张/u, 個: /[一1]个/u, つ: /[一1]个/u, 皿: /[一1]盘/u, 本: /[一1](?:把|本|瓶|支)/u };
    const one = english ? /\b(?:(?:one|1)(?! (?:person|pair|group|couple|of)\b)|an umbrella|a (?:plate|dish|ticket|map|copy|sheet|card))\b/u
      : classifiers[counter] || /[一1](?:张|个|份|把|盘|本)/u;
    const together = english ? /\b(?:share|shared|sharing|in total|altogether|between|for (?:the )?(?:two|three|both|2|3))\b/u
      : /共用|合用|一共|总共|合计|共[一1]|[两三2]个?人分一/u;
    const distribute = /(?:ずつ|づつ|1人(?:に|あたり|につき)?1[個つ枚皿本]|各自)/u;
    const choice = handout(phrase, offer);
    if (parts && (choice || previous.options.length)) {
      const positiveEach = distribute.test(phrase.split(/(?:では|じゃ)なくて?/u).pop()) && !/(?:では|じゃ)ありません$/u.test(phrase);
      const eachPart = positiveEach ? parts.yes : parts.no;
      const sharedPart = positiveEach ? parts.no : parts.yes;
      const total = /^(?:全部で|合計)2[個つ]/u.test(phrase);
      if (per.test(eachPart) && one.test(eachPart) && !per.test(sharedPart) && together.test(sharedPart) &&
          mentioned.test(text) && (total ? two.test(sharedPart) : one.test(sharedPart))) return clear;
    }
    if (!parts && !/では|じゃ|ない|ません|[。！？]|回/u.test(phrase) && !/(?:\bnot\b|n't\b|不|没)/u.test(text)) {
      if (/2人組ごとに1枚/u.test(phrase) &&
          (english ? /\bone\b.{0,35}\b(?:per|each) (?:pair|group of two)\b/u : /每组[两二2]人.{0,5}一张/u).test(text)) return clear;
      if (counter && people && one.test(text) && !/[2-9][枚個つ皿本]|[0-9]{2}/u.test(phrase)) {
        if (distribute.test(phrase) && per.test(text) && (people === "1" || mentioned.test(text))) return clear;
        if (!distribute.test(phrase) && !per.test(text) && mentioned.test(text) && together.test(text)) return clear;
      }
    }
    const explicit = /(?:では|じゃ)ありません$/u.test(phrase);
    const simple = /^2人で1[つ個]です$/u.test(phrase)
      ? offer("2人で合計1つ", "One in total for two people.", "两个人一共一个。", "liǎng ge rén yī gòng yī ge")
      : /^2人に1[つ個]ずつです$/u.test(phrase)
        ? offer("2人に1つずつ", "One each for two people.", "两个人各一个。", "liǎng ge rén gè yī ge") : undefined;
    const prompt = /では|じゃ/u.test(phrase) ? "合計と1人あたりの数、どちらを否定しているかを確認してください。"
      : "合計と1人あたりの数や回数を確認してください。";
    return ask("amount", prompt, choice || simple || (explicit ? previous.options[0] : undefined));
  }

  function destination(phrase, text, english, offer, previous) {
    const stop = /^(?:私[はが])?(次(?:(?:では|じゃ)なくて?その次|の次)?(?:の(?:バス停|停留所|駅))?|(?:あと)?[12](?:つ(?:先|目)の(?:バス停|停留所|駅)|駅(?:先|目)?))で(降ります|降りる予定です|おります|下車します|は?降り(?:ません|ない)|降りたいのですが着いたら教えて(?:もらえ|いただけ)ますか[？?]?)$/u.exec(phrase);
    const prompt = "降りるのは次の駅・停留所ですか、それともその次ですか？";
    if (!stop) return ask("stop", previous.prompt || "誰がどの駅・停留所で降りるか確認してください。");
    const [, location, action] = stop;
    const contrastive = location.includes("なく");
    const later = contrastive || /次の次|2/u.test(location);
    const planned = action.includes("予定");
    const notify = action.includes("教えて");
    const next = english ? /\b(?:next (?:bus )?(?:stop|station|one)|in (?:one|1) (?:stop|station))\b/u
      : /下(?:[一1]个?)?(?:公交车|公车|巴士|车)?站|(?:再过|还有|前面)[一1]个?车?站/u;
    const following = english ? /\b(?:(?:(?:bus )?(?:stop|station)|one) after (?:the )?next|second (?:bus )?(?:stop|station)|in (?:two|2) (?:stops|stations))\b/u
      : /下下(?:一个|个)?(?:公交车|公车|巴士|车)?站|(?:再过|还有)[两二2]站|第[二2]个?(?:公交车|公车|巴士|车)?站/u;
    if (/ません|ない/u.test(action)) {
      const stay = english ? /\bi(?:'m not| am not| won't| will not| don't) (?:get(?:ting)? off|alight)\b/u
        : /^(?:我)?(?:在.{1,9})?不(?:会)?(?:在.{1,9})?下车/u;
      return !contrastive && stay.test(text) && (later ? following.test(text) : next.test(text) && !following.test(text))
        ? clear : ask("stop", "降りない駅と、降りる駅を取り違えていないか確認してください。");
    }
    const parts = contrast(text, english);
    const arrival = parts ? parts.yes : text;
    const position = later ? following.test(arrival) : next.test(arrival) && !following.test(arrival);
    const gettingOff = english ? /\bi(?:'m|'ll| am| will)?\b.{0,32}\b(?:get(?:ting)? off|alight)\b/u : /下车/u;
    const plan = english ? /\b(?:plan(?:ning)?|intend(?:ing)?)\b/u : /计划|打算|预计|准备/u;
    const request = english ? /\b(?:let me know|tell me|remind me|notify me)\b/u : /(?:提醒|告诉|通知)我/u;
    if (position && gettingOff.test(arrival) && (contrastive ? parts && next.test(parts.no) : !parts) &&
        (!planned || plan.test(text)) && (!notify || request.test(text)) &&
        !(english ? /\b(?:you|he|she|they) (?:will )?get off\b/u : /[他她你您]|别|不|没/u).test(arrival)) return clear;
    const bus = location.includes("バス");
    const place = bus ? "bus stop" : location.includes("駅") ? "station" : "stop";
    const station = bus ? "巴士站" : "站";
    const label = (later ? "次の次" : "次") + (planned ? "で降りる予定" : notify ? "で降りたいので、着いたら知らせてほしい" : "で降りる");
    const start = planned ? "I plan to" : notify ? "I’d like to" : "I’ll";
    return ask("stop", prompt, offer(label,
      start + " get off at the " + (later ? place + " after next" : "next " + place) +
        (contrastive ? ", not the next one" : "") + "." + (notify ? " Could you let me know when we get there?" : ""),
      "我" + (planned ? "打算" : notify ? "想" : "") + "在" + (later ? "下下" : "下一") + (bus ? "个" : "") +
        station + "下车" + (contrastive ? "，不是下一站" : "") + "。" + (notify ? "到了请提醒我，好吗？" : ""),
      "wǒ " + (planned ? "dǎ suàn " : notify ? "xiǎng " : "") + "zài " + (later ? "xià xià " : "xià yī ") +
        (bus ? "ge bā shì " : "") + "zhàn xià chē" + (contrastive ? "，bù shì xià yī zhàn" : "") +
        (notify ? "。dào le qǐng tí xǐng wǒ，hǎo ma" : "")));
  }

  function repeatInvitationIntent(phrase) {
    const request = /(?:また(?:今度)?|次も|次回も|次はまた)(?:(?:私|僕|ぼく)を)?誘って(?:ね|ください|ほしい)?$/u.exec(phrase);
    if (!request) return null;
    const response = phrase.slice(0, request.index).replace(/(?:けど|けれども?|が|。)$/u, "");
    const subject = /^(?:(私|僕|ぼく)は)?(今日|今回)は(?:(私|僕|ぼく)は)?/u.exec(response);
    if (!subject || (subject[1] && subject[3])) return null;
    const action = response.slice(subject[0].length);
    const decline = /^(?:そのお?誘い[はを])?遠慮(?:しておく|しとく|しておきます|します)$/u;
    if (!decline.test(action) && !/^(?:参加しません|参加を見送ります|行かない|やめておく)$/u.test(action)) return null;
    return { when: subject[2] === "今日" ? "今天" : "这次", speaker: "我", inviter: "你", guest: "我" };
  }

  function invitationEvents(text) {
    const sentence = text.replace(/[。.!！]$/u, "");
    const clauses = sentence.split(/[,，。;；]/u);
    if (clauses.length === 1) {
      const contrast = sentence.search(/不过|但是|但/u);
      if (contrast < 1) return null;
      clauses.splice(0, 1, sentence.slice(0, contrast), sentence.slice(contrast));
    }
    if (clauses.length !== 2) return null;
    const response = /^(我|你|他|她)?(今天|这次|明天)(我|你|他|她)?(就先|就|先)?(不)?(去|参加|接受(?:那个|这个)?邀请)了$/u.exec(clauses[0]);
    if (!response) return null;
    const [, before, when, after, marker, negative, action] = response;
    if (before && after) return null;
    const speaker = before || after;
    if (!speaker && marker !== "就先") return null;
    const request = /^(?:不过|但是|但)?(请)?(?:下次|下回|下一次)(你|我|他|她)?(请)?再(约|邀请|叫上|叫)(我|你|他|她)(一起去|一起参加)?(吧|哦)?$/u.exec(clauses[1]);
    if (!request) return null;
    const [, polite, inviter, please, verb, guest, jointActivity, particle] = request;
    if (polite && (inviter || please)) return null;
    if (inviter && !please && !particle) return null;
    if (verb === "叫" && !jointActivity && !polite && !please && !particle) return null;
    return {
      when, speaker: speaker || "我", declined: negative === "不",
      blunt: action.startsWith("接受"), inviter: inviter || "你", guest
    };
  }

  function invitation(phrase, text, english, offer) {
    const prompt = "自分が誘いを断るのか、返事を保留するのか、相手に行動を控えてほしいのか確認してください。";
    const repeat = english ? null : repeatInvitationIntent(phrase);
    if (repeat) {
      const events = invitationEvents(text);
      if (!events || !events.declined || events.when !== repeat.when || events.speaker !== repeat.speaker ||
          events.inviter !== repeat.inviter || events.guest !== repeat.guest) {
        const when = repeat.when === "今天" ? "今日" : "今回";
        return ask("invitation", when + "は自分が断り、次はまた誘ってほしいという意味が両方とも伝わるか確認してください。");
      }
      if (events.blunt) return ask("invitation", "「不接受」はきっぱり断る響きがあります。「今回は見送るけど、また誘ってね」という気持ちに合っていますか？");
      return clear;
    }
    if (/参加でき(?:ません|ない)/u.test(phrase) && /(?:今度|次回|次も|また).{0,8}誘って(?:ください|ほしい|ね|$)/u.test(phrase)) {
      return ask("invitation", "今回は参加できないことと、次はまた誘ってほしいことの両方が伝わるか確認してください。");
    }
    if (/遠慮(?:なく|せず|しな(?:い|くて))/u.test(phrase)) {
      return (english ? /\b(?:feel free|don't hesitate|do not hesitate|no need to be shy|help yourself)\b/u : /不用客气|不必客气|别客气|尽管|请随[意时]|不要客气/u).test(text)
        ? clear : ask("invitation", "遠慮しないでほしいという勧めが、禁止や辞退になっていないか確認してください。");
    }
    const talk = english ? /\b(?:talk|discuss|mention|speak)\b/u : /说|谈|提起|聊/u;
    const negative = english ? /\b(?:not|never|avoid)\b|n't\b/u : /不|没|别/u;
    if (/話(?:題)?(?:は|を)/u.test(phrase)) {
      return talk.test(text) && negative.test(text) && (english ? /\bi\b/u : /现在|现在就|先不/u).test(text)
        ? clear : ask("invitation", "食事や誘いを断るのか、その話を今はしないのか確認してください。");
    }
    const meal = /^(今日|明日)の(食事|夕食|昼食|ランチ)は遠慮(?:し(?:ておき)?ます|させていただきます)$/u.exec(phrase);
    const thanks = /^(?:誘ってくれてありがとう|お誘いありがとうございます|ご招待ありがとうございます)[。.!！]?(?:でも)?今回は/u;
    const grateful = !thanks.test(phrase) || (english ? /\bthanks?\b/u : /谢谢|感谢/u).test(text);
    const refusal = english ? /\bi(?:'ll| will| must| have to| am going to)? (?:pass\b|decline\b|sit .* out|(?:will not|won't|can't|cannot|can’t) (?:participate|attend|come|join|go|make it))/u
      : /(?:我|这次).{0,5}(?:不(?:去|参加|来)|不能(?:参加|去|来)|没法(?:去|参加)|去不了|来不了|谢绝|婉拒)/u;
    if (meal) {
      const tomorrow = meal[1] === "明日";
      const [name, han, sound] = meal[2] === "食事" ? ["meal", "这顿饭", "zhè dùn fàn"]
        : meal[2] === "夕食" ? ["dinner", "晚饭", "wǎn fàn"] : ["lunch", "午饭", "wǔ fàn"];
      if (refusal.test(text) && text.includes(english ? name : han) && text.includes(english
        ? tomorrow ? "tomorrow" : "today" : tomorrow ? "明天" : "今天")) return clear;
      return ask("invitation", prompt, offer(meal[1] + "の" + meal[2] + "を自分が辞退する",
        "I’ll pass on " + (tomorrow ? "tomorrow’s " : "today’s ") + name + ".",
        (tomorrow ? "明天" : "今天") + han + "我就不参加了。",
        (tomorrow ? "míng tiān " : "jīn tiān ") + sound + " wǒ jiù bù cān jiā le"));
    }
    const current = english ? /\bthis time\b/u : /这次|这回/u;
    const future = english ? /\bnext time\b/u : /下次|下一次/u;
    const unable = english ? /\b(?:cannot|can't|unable to|won't be able to) (?:go|come|join|attend|make it|participate)\b/u
      : /不能(?:去|参加|来)|去不了|来不了|无法参加|没法(?:去|参加|来)/u;
    if (/今回は行ける.{0,6}次は行け(?:ない|ません)/u.test(phrase)) {
      const split = text.split(/[,，。;]|\bbut\b|但是/u);
      return grateful && split.some(part => current.test(part) && !negative.test(part) &&
        (english ? /\bcan (?:go|come|make it)\b/u : /(?:可以|能)去/u).test(part)) &&
        split.some(part => future.test(part) && unable.test(part)) ? clear : ask("invitation", prompt);
    }
    if (/また誘って/u.test(phrase)) {
      return grateful && current.test(text) && unable.test(text) &&
        (english ? /invite me (?:again|next time)/u : /(?:再|下次).{0,3}邀请我/u).test(text) ? clear : ask("invitation", prompt);
    }
    const intent = phrase.replace(thanks, "").replace(/^今回は/u, "");
    const defer = intent === "返事を保留します";
    const cannot = intent === "参加できません";
    const simple = (thanks.test(phrase) || phrase.startsWith("今回は")) && (defer || cannot ||
      /^(?:遠慮(?:し(?:ておき)?ます|させていただきます)|参加を見送ります|参加しません|辞退します|やめておきます)$/u.test(intent));
    if (!simple) return ask("invitation", prompt);
    const delay = english ? /\b(?:hold off on (?:answering|replying)|reply later|get back to you|postpone my (?:reply|response)|haven't decided)\b/u
      : /暂缓(?:回[复答]|答复)|晚点再(?:回复|答复)|还没决定/u;
    const accepted = english ? /\bi(?:'ll| will| can) (?:go|join|attend|participate|come)\b/u
      : /(?:这次|我)(?:会|可以|能)(?:去|参加|来)/u;
    if (grateful && !accepted.test(text) && (defer ? delay.test(text) && !refusal.test(text)
      : current.test(text) && !future.test(text) && !delay.test(text) && (cannot ? unable : refusal).test(text))) return clear;
    if (!thanks.test(phrase)) return ask("invitation", prompt);
    const [label, reply, chinese, reading] = defer
      ? ["返事を保留する", "I’ll hold off on answering for now.", "这次我想晚点再答复。", "zhè cì wǒ xiǎng wǎn diǎn zài dá fù"]
      : cannot ? ["今回は参加できない", "I can’t attend this time.", "这次我不能参加。", "zhè cì wǒ bù néng cān jiā"]
        : ["今回は辞退する", "I’ll pass this time.", "这次我就不参加了。", "zhè cì wǒ jiù bù cān jiā le"];
    return ask("invitation", prompt, offer("お礼を言い、" + label, "Thanks for inviting me. " + reply,
      "谢谢你的邀请。" + chinese, "xiè xie nǐ de yāo qǐng。" + reading));
  }

  const weekdays = ["mon(?:day)?", "tue(?:sday)?", "wed(?:nesday)?", "thu(?:rsday)?", "fri(?:day)?", "sat(?:urday)?", "sun(?:day)?"];
  const relativeDays = [
    [/明後日|あさって/u, /\b(?:day after tomorrow|in (?:two|2) days|(?:two|2) days from (?:now|today))\b/u, /(?:^|[^大])后天/u],
    [/明日(?!香)|あした/u, /\btomorrow\b/u, /明天|明日/u],
    [/今日|きょう(?=は|の|に|も|中|まで|から|です|$)/u, /\b(?:today|tonight|this (?:morning|afternoon|evening))\b/u, /今天|今日|今早|今晚/u],
    [/(?<!一)昨日|きのう/u, /\byesterday\b/u, /昨天|昨日/u],
    [/一昨日|おととい/u, /\b(?:day before yesterday|(?:two|2) days ago)\b/u, /(?:^|[^大])前天/u]
  ];
  const calendar = [
    ...relativeDays,
    ...weekdays.map((name, index) => [
      new RegExp("月火水木金土日"[index] + "曜", "u"),
      new RegExp("\\b" + name + "\\b", "u"),
      new RegExp("(?:星期|周|週|礼拜|禮拜)" + (index === 6 ? "[日天]" : "一二三四五六"[index]), "u")
    ])
  ];

  function dateReview(phrase, text, english) {
    const dates = calendar.filter(([day]) => day.test(phrase));
    if (!dates.length) return;
    if (dates.length === 2 && /曜(?:日)?から.+曜(?:日)?(?:に|へ|まで)/u.test(phrase)) {
      const [from, to] = dates.sort(([first], [second]) => phrase.search(first) - phrase.search(second));
      const first = from[english ? 1 : 2];
      const second = to[english ? 1 : 2];
      const intended = text.search(first);
      const changed = text.search(second);
      const backToFront = changed >= 0 && changed < intended &&
        (english ? /\bfrom\b/u : /[从從由]/u).test(text.slice(0, changed)) &&
        (english ? /\bto\b/u : /至|到|改[成为為]/u).test(text.slice(changed, intended));
      if (intended < 0 || changed < 0 || backToFront) {
        return ask("date", "変更前と変更後、または開始と終了の曜日を確認してください。");
      }
    }
    function has(fragment, day) {
      const words = english && day === relativeDays[1] ? fragment.replace(/day after tomorrow/gu, "")
        : english && day === relativeDays[3] ? fragment.replace(/day before yesterday/gu, "") : fragment;
      return day[english ? 1 : 2].test(words);
    }
    const split = phrase.split(/(?:では|じゃ)なくて?/u);
    const denied = dates.find(([day]) => day.test(split[0]));
    const wanted = split.length === 2 && dates.find(([day]) => day.test(split[1]));
    const parts = contrast(text, english);
    if (denied && denied === wanted && split[0].includes("まで") !== split[1].includes("まで")) {
      const deadline = english ? /\b(?:by|before|until|no later than)\b/u : /之前|以前|为止|截至|[一二三四五六日天]前/u;
      if (!parts || !has(parts.no, denied) || !has(parts.yes, wanted) ||
          deadline.test(parts.no) !== split[0].includes("まで") || deadline.test(parts.yes) !== split[1].includes("まで")) {
        return ask("direction", "その日までの期限と、その日に行う予定を取り違えていないか確認してください。");
      }
      return;
    }
    if (denied && wanted && denied !== wanted) {
      if (!parts || !has(parts.no, denied) || !has(parts.yes, wanted) || has(parts.no, wanted) || has(parts.yes, denied)) {
        return ask("direction", "否定している日と、実際に伝えたい日が逆になっていないか確認してください。");
      }
      return;
    }
    if (dates.length !== 1) return;
    const day = dates[0];
    const another = calendar.some(other => other !== day &&
      relativeDays.includes(other) === relativeDays.includes(day) && has(text, other));
    const predicate = phrase.replace(day[0], "");
    const assertion = /^日?(?:です|だ|(?:では|じゃ)(?:ありません|ない(?:です)?))?$/u.test(predicate);
    const negated = Boolean(parts && has(parts.no, day) && !has(parts.yes, day));
    const timeSensitive = /予約|提出|締め切|待ち合わせ|行け|来られ|来れ|参加でき|予定|延期|集合/u.test(phrase);
    if ((!has(text, day) && (day === relativeDays[0] || day === relativeDays[4] || another || timeSensitive || assertion)) ||
        (assertion && negated !== /では|じゃ/u.test(predicate)) ||
        (!assertion && another && negated && !/ではな|じゃな/u.test(phrase))) {
      return ask("date", "原文と訳文で日付や曜日が一致しているか確認してください。");
    }
  }

  function polarity(phrase, text, english, previous) {
    const ban = /(?:ご?遠慮(?:ください|下さい|願います)|禁止(?:です)?|ないで(?:ください|下さい)|てはいけません|てはだめです)$/u;
    const restriction = english
      ? /\b(?:no(?! (?:problem|need|worries)\b)|never|do not|don't|must not|may not|not allowed|not permitted|forbidden|prohibited|refrain|avoid|banned)\b/u
      : /别|勿|禁止|严禁|不得|不要|不能|不许|不准|谢绝|请免|避免|不可以|不允许/u;
    if (ban.test(phrase) && !/遠慮しないで/u.test(phrase)) {
      const reversed = english ? /\b(?:(?:don't|not|never) (?:avoid|refrain|hesitate)|i(?:'ll| will) (?:refrain|avoid))\b/u
        : /(?:不用|不必|不再|不要)(?:禁止|避免|谢绝|客气)|我会避免/u;
      if (!restriction.test(text) || reversed.test(text)) {
        return ask("negation", "禁止や「しないでほしい」が、許可や勧めになっていないか確認してください。");
      }
      return clear;
    }
    const inability = /(?:行け|来られ|来れ|でき)(?:ない|ません|なかった|ませんでした)/u;
    const notGoing = /行かない|行きません|来ない|来ません|参加し(?:ない|ません)/u;
    const cannot = english ? /\b(?:cannot|can't|could not|couldn't|unable to|not able to|impossible|unavailable|won't be able to|no way to)\b/u
      : /不能|无法|不行|没法|没能|不可以|办不到|做不到|[去来做用]不了|没办法/u;
    const willNot = english ? /\b(?:never|not (?:be )?(?:go|come|attend|participat|join)|(?:won't|don't|doesn't|can't|cannot) (?:go|come|attend|participat|join))/u
      : /(?:不|没)(?:会|能|想|打算)?(?:去|来|参加|到)|[去来]不了/u;
    const ending = phrase.replace(/(?:んです(?:よ)?|です|のです)?[よね]?[？?]?$/u, "");
    const simple = /(?:ない|ません|なかった|ませんでした)$/u.test(ending);
    if (simple && (inability.test(ending) || notGoing.test(ending))) {
      const motion = /(?:行け|来られ|来れ|参加でき)(?:ない|ません|なかった|ませんでした)$/u.test(ending);
      const unableToGo = english
        ? /\b(?:cannot|can't|could not|couldn't|unable to|not able to|won't be able to) (?:go|come|make it|join|attend|participate|be there)\b/u
        : /(?:不能|无法|没法|没能|不可以|没办法)(?:再|够)?(?:去|来|参加|出席)|[去来]不了/u;
      const preserved = motion ? unableToGo : inability.test(ending) ? cannot : willNot;
      const declinedPickup = notGoing.test(ending) && /迎えに(?:は)?(?:行|来)/u.test(ending) &&
        (english ? /\b(?:won't|will not|not going to) (?:pick|collect|fetch)\b/u :
          /不(?:会|打算)?(?:来|去)?接/u).test(text);
      const inverted = english ? /\b(?:cannot|can't|not) (?:not|avoid) (?:go|come|attend|join)/u : /不是不能|不能不|不得不|并非不能/u;
      if ((!declinedPickup && !preserved.test(text)) || inverted.test(text)) return ask("negation", "「しない」「できない」の対象と、否定の向きを確認してください。");
      return clear;
    }
    if (/^(?:私[はが])?(?:(?:明後日|あさって|明日|今日)[はも]?)?(?:行け|行き|来|来られ|参加でき|参加し)ます$/u.test(phrase) &&
        (cannot.test(text) || willNot.test(text))) return ask("negation", "「できる」が「できない」に変わっていないか確認してください。");
    return previous.topic === "date" ? clear : previous;
  }

  const relatives = {
    母: ["mother", "妈妈", "mā ma", /\b(?:mom|mum|mother)\b/u, /妈|母亲/u],
    父: ["father", "爸爸", "bà ba", /\b(?:dad|father)\b/u, /爸|父亲/u],
    姉: ["older sister", "姐姐", "jiě jie", /\b(?:older|elder|big) sister\b/u, /姐|姊/u],
    妹: ["younger sister", "妹妹", "mèi mei", /\b(?:younger|little) sister\b/u, /妹/u],
    兄: ["older brother", "哥哥", "gē ge", /\b(?:older|elder|big) brother\b/u, /哥/u],
    弟: ["younger brother", "弟弟", "dì di", /\b(?:younger|little) brother\b/u, /弟/u],
    私: ["", "我", "wǒ", /\b(?:i|me)\b/u, /我(?!的\p{Script=Han}|们|妈|爸|哥|姐|姊|弟|妹|朋友|同学|儿子|女儿)/u],
    君: ["", "你", "nǐ", /\byou\b/u, /[你您](?!的\p{Script=Han}|们|妈|爸|哥|姐|姊|弟|妹)/u],
    息子: ["son", "儿子", "ér zi", /\bson\b/u, /儿子/u],
    娘: ["daughter", "女儿", "nǚ ér", /\bdaughter\b/u, /女儿/u],
    子供: ["child", "孩子", "hái zi", /\b(?:child|kid)\b/u, /孩子|小孩/u],
    友達: ["friend", "朋友", "péng you", /\bfriend\b/u, /朋友/u],
    先生: ["teacher", "老师", "lǎo shī", /\bteacher\b/u, /老师/u]
  };
  const places = {
    学校: ["school", "学校", "xué xiào", /\bschool\b/u, /学校|校门|校内|放学/u],
    駅: ["the station", "车站", "chē zhàn", /\bstation\b/u, /站/u],
    空港: ["the airport", "机场", "jī chǎng", /\bairport\b/u, /机场|航站楼/u],
    病院: ["the hospital", "医院", "yī yuàn", /\bhospital\b/u, /医院/u],
    ホテル: ["the hotel", "酒店", "jiǔ diàn", /\bhotel\b/u, /酒店|饭店|旅馆/u],
    公園: ["the park", "公园", "gōng yuán", /\bpark\b/u, /公园/u],
    図書館: ["the library", "图书馆", "tú shū guǎn", /\blibrary\b/u, /图书馆/u],
    会社: ["the office", "公司", "gōng sī", /\b(?:office|work|company)\b/u, /公司|办公室|单位/u],
    寮: ["the dorm", "宿舍", "sù shè", /\bdorm(?:itory)?\b/u, /宿舍/u],
    家: ["home", "家", "jiā", /\b(?:home|house)\b/u, /家/u],
    職場: ["work", "公司", "gōng sī", /\b(?:workplace|office|work)\b/u, /公司|单位|上班/u],
    美術館: ["the art museum", "美术馆", "měi shù guǎn", /\b(?:art museum|gallery)\b/u, /美[术術]馆|艺术馆/u],
    博物館: ["the museum", "博物馆", "bó wù guǎn", /\bmuseum\b/u, /博物馆/u],
    動物園: ["the zoo", "动物园", "dòng wù yuán", /\bzoo\b/u, /动物园/u],
    フェリー乗り場: ["the ferry terminal", "码头", "mǎ tou", /\bferry (?:terminal|pier|port)\b/u, /码头/u]
  };

  function pickupChoice(phrase, offer) {
    const slots = /^([母父姉妹兄弟私])[がは]([母父姉妹兄弟私])を(学校|駅|空港|病院|ホテル|公園|図書館)(?:まで|へ|に)迎えに[行い](?:きました|った)$/u.exec(phrase);
    if (!slots || slots[1] === slots[2]) return undefined;
    const [, who, whom, where] = slots;
    const actor = relatives[who];
    const passenger = relatives[whom];
    const place = places[where];
    return offer(who + "が" + where + "に行って" + whom + "を迎える（過去）",
      (who === "私" ? "I" : "My " + actor[0]) + " went to " + place[0] + " to pick " +
        (whom === "私" ? "me up" : "up my " + passenger[0]) + ".",
      actor[1] + "去" + place[1] + "接" + passenger[1] + "了。",
      actor[2] + " qù " + place[2] + " jiē " + passenger[2] + " le.");
  }

  function journey(phrase, text, english) {
    if (!/飛行機|列車|電車|新幹線|バス|船|便は|駅|空港|出発|出港|到着|入港|空路|フェリー|タクシー|降ろし|乗せて/u.test(phrase) ||
        /ではなく|じゃなく|ない|ません/u.test(phrase) ||
        (english ? /\b(?:not|never)\b|n't\b/u :
          /(?:不|没|别|勿)(?:有|会|能|要|法)?(?:离|出|起|开|发|到|抵|进|靠|降|[上下]车)/u).test(text)) return null;
    const departure = /出発|出港|出航|離陸|発車|を出(?:ます|る|まし|た|て|発)/u.test(phrase);
    const arrival = /到着|着陸|入港|着く|に着(?:き|い|け)/u.test(phrase);
    const leave = english ? /\b(?:leav(?:e|es|ing)|left (?!turn)|depart\w*|take(?:s)? off|took off|sail(?:s|ed)? (?:from|out))\b/u
      : /离开|出发|起飞|出港|启航|开出|发车|驶离/u;
    const arrive = english ? /\b(?:arriv\w*|reach(?:es|ed|ing)?|land(?:s|ed|ing)?|get(?:s|ting)? (?:to|in))\b/u
      : /到达|抵达|进港|入港|靠岸|降落|进站|到站|(?:已经|几点)到/u;
    if (departure !== arrival && leave.test(text) !== arrive.test(text) && departure !== leave.test(text)) {
      return ask("opposite", "出発する場所・時刻と、到着する場所・時刻が逆になっていないか確認してください。");
    }
    const board = /(?:人|客|生|私|員)を(?:乗せ|乗車させ)|乗せて(?:くれ|もらえ|いただけ|ください)/u.test(phrase);
    const alight = /(?:人|客|生|私|員)を(?:降ろ|下ろ|降車させ)|降ろして(?:くれ|もらえ|いただけ|ください)/u.test(phrase);
    const getOn = english ? /\b(?:pick\w* .{0,22}\bup|board\w*|get on)\b/u : /上车|上船|登机|接(?:人|客|乘客)/u;
    const getOff = english ? /\b(?:drop\w* .{0,22}\boff|get off|disembark\w*|let .{1,22} off)\b/u : /下车|下船|下机|落客/u;
    if (board !== alight && getOn.test(text) !== getOff.test(text) && board !== getOn.test(text)) {
      return ask("transport", "人を乗せるのか、降ろすのかが逆の可能性があります。");
    }
    return null;
  }

  function speakerRole(phrase, text, english) {
    const speaker = /私[はが]|私から/u.test(phrase);
    const recipient = /私(?:だけ)?[にをへ]|私のために/u.test(phrase) ||
      (!speaker && /(?:に|から).{0,20}(?:教わ|(?:教えて|手伝って|見せて|おごって|奢って)もら)/u.test(phrase));
    const owner = /私[はが](?:友達|友人|同級生|同僚|先生|お?隣さん|隣人|[父母兄弟姉妹])の[^はがをに]{1,8}を/u;
    const transferred = english
      ? /\b(?:friend|neighbou?r|classmate|colleague|teacher|mom|mum|dad|mother|father|brother|sister) (?:\w+ ){1,3}my \w+/u
      : /(?:朋友|同学|同事|老师|邻居|妈妈|爸爸|哥哥|弟弟|姐姐|妹妹)[^的我，。]{1,6}我的/u;
    if (owner.test(phrase) && !/もら|られ|くれ|頼ん|代わり|ではなく|じゃなく/u.test(phrase) &&
        !(english ? /\b(?:i|me)\b|'s\b/u : /我[把给]|替我/u).test(text) && transferred.test(text)) {
      return ask("role", "誰のものに、誰が何をしたかが入れ替わっていないか確認してください。");
    }
    if (/から.{0,12}借り/u.test(phrase) && !/(?:私|僕|俺)から/u.test(phrase) &&
        (english ? /\bi (?:lent|loaned) /u : /我(?:把.{1,10})?借给/u).test(text)) {
      return ask("role", "貸した人と借りた人が入れ替わっていないか確認してください。");
    }
    if (speaker === recipient || /じゃなく|ではなく|させ|してもら|たのむ|頼ん|と言|た後|くれたら|私たち|とき|時に|たら|ので/u.test(phrase) ||
        (english ? /\b(?:been|am|was|were|is|are) (?:being )?(?:called|taught|invited|shown|treated|given)\b/u :
          /被|让我|叫我|请我帮/u).test(text)) return null;
    const frames = [
      [/教え|教わ/u, /\b(?:teach|taught|teaching)\b/u, /教(?!室|师|育|授|学)|告诉/u],
      [/おご|奢|招待|誘[うっい]/u, /\b(?:treat\w*|invit\w*|ask\w* out)\b/u, /邀请|请(?=我|你|您|他|她|朋友|同学|大家)/u],
      [/電話|連絡/u, /\b(?:call(?:ing|ed)?|phon(?:e|ed|ing)|contact(?:ed|ing)?|(?:gave|give|giving)(?= .{1,32} a call))\b/u, /打(?:的|了|过|个)?电话|致电|联系/u],
      [/見せ/u, /\b(?:show|showing|showed)\b/u, /给.{1,8}看|展示/u],
      [/助け|手伝/u, /\b(?:help|helping|helped)\b/u, /帮(?:助)?/u]
    ];
    const actions = frames.filter(([source]) => source.test(phrase));
    if (actions.length !== 1) return null;
    const action = (english ? actions[0][1] : actions[0][2]).exec(text);
    if (!action) return null;
    const before = text.slice(0, action.index);
    const after = text.slice(action.index);
    const first = english ? /\bi(?:'ll|'m|'ve| will| did| can| could| would| am| have| was)? $/u.test(before)
      : /(?:^|[^给向对叫请让])我(?:来|要|想|会|将|可以|曾经|已经|刚才|刚刚|先|也|还|给[^，。]{1,6}|向[^，。]{1,6})?$/u.test(before);
    const second = english ? /\b(?:to )?me\b/u.test(after) : /(?:给|向)我$/u.test(before) ||
      /^(?:教|告诉|请|邀请|打(?:了|个)?电话|致电|联系|帮|帮助|给|展示)(?:了|过|给|了给)?我(?!们|的\p{Script=Han}|妈|爸|哥|姐|姊|弟|妹|朋友|同学)/u.test(after);
    if (first !== second && first !== speaker) {
      return ask("role", "自分がする側か、してもらう側か、相手と入れ替わっていないか確認してください。");
    }
    return null;
  }

  const routeNames = new RegExp("(" + Object.keys(places).join("|") + ")(?:まで|に|へ|で|から)", "u");
  const journeyPair = new RegExp("(" + Object.keys(places).join("|") + ")から(" +
    Object.keys(places).join("|") + ")(?:へ|まで|に)", "u");

  function reversedRoute(phrase, text, english) {
    const column = english ? 3 : 4;
    const route = journeyPair.exec(phrase);
    let origin, goal;
    if (route) {
      if (route[1] === route[2]) return false;
      origin = places[route[1]][column];
      goal = places[route[2]][column];
    } else {
      if (english) return false;
      const names = /(\p{Script=Han}{2,6})から(\p{Script=Han}{2,6})(?:へ|まで|に)/u.exec(phrase);
      if (!names || names[1] === names[2]) return false;
      const sharedName = name => name.replace(/\p{Script=Han}/gu, letter => simplified[letter] || letter);
      const first = sharedName(names[1]);
      const second = sharedName(names[2]);
      origin = { test: value => value.includes(first) };
      goal = { test: value => value.includes(second) };
    }
    const from = english ? /\bfrom\s+(.{1,46}?)(?= (?:to|back|over|for|and|towards?) |[.,!?]|$)/u
      : /(?:从|由|自)([^到去往至回，。]{1,12})/u;
    const toward = english ? /\b(?:to|towards?)\s+(.{1,46}?)(?= from |[.,!?]|$)/u
      : /(?:到|往|去|至|回)([^从，。]{1,12})/u;
    const start = from.exec(text)?.[1] || "";
    const end = toward.exec(text)?.[1] || "";
    return goal.test(start) && origin.test(end) && !origin.test(start) && !goal.test(end);
  }

  function reversedRide(phrase, text, english, verb) {
    if (!verb) return false;
    const names = phrase.replace(/子ども/gu, "子供").replace(/お([父母兄姉])(?:さん|ちゃん)/gu, "$1")
      .replace(/(?:僕|ぼく|俺|わたし)/gu, "私").replace(/あなた|きみ/gu, "君").replace(/友だち|友人/gu, "友達");
    const people = [...names.matchAll(/(友達|子供|息子|先生|[父母兄弟姉妹私君娘])(は|が|に|を|から|です|だ|$)/gu)];
    const actor = people.find(person => /^(?:は|が|です|だ|$)$/u.test(person[2]))?.[1];
    const rider = people.find(person => person[2] === "を")?.[1];
    const assisted = /てもら(?:う|い|え|っ)/u.test(names);
    const driver = assisted ? people.find(person => /^(?:に|から)$/u.test(person[2]))?.[1] : actor;
    const passenger = rider || (assisted ? actor || "私" : undefined);
    if (!driver || !passenger || driver === passenger) return false;
    const pattern = (who, other) => {
      if (!english) return relatives[who][4];
      if (/[兄弟]/u.test(who) && !/[兄弟]/u.test(other)) return /\bbrother\b/u;
      if (/[姉妹]/u.test(who) && !/[姉妹]/u.test(other)) return /\bsister\b/u;
      return relatives[who][3];
    };
    const passive = (english ? /\b(?:was|were|is|are|am|been|being|be|got) (?:just |already )?(?:picked|taken|driven|dropped|collected|brought|sent|met)\b.{0,60}\bby /u : /被/u).test(text);
    const fronted = english ? -1 : text.slice(0, verb.index).search(/把|被/u);
    const split = fronted === -1 ? verb.index : fronted;
    const before = text.slice(0, split);
    const after = text.slice(split);
    const left = passive ? after : before;
    const right = passive ? before : after;
    const subject = pattern(driver, passenger);
    const object = pattern(passenger, driver);
    return object.test(left) && subject.test(right) && !subject.test(left) && !object.test(right);
  }

  function travel(phrase, text, english, offer) {
    if (!/迎え|送[るりっら]|届[けく]|連れて|から/u.test(phrase)) return null;
    if (/ではなく|じゃなく|ないで|ません(?!か)|見送|出迎|送り迎え|送迎|迎え.{0,24}送|送.{0,24}迎え/u.test(phrase) ||
        (english ? /\b(?:not|never|instead of)\b|n't\b/u : /不|没|别|勿/u).test(text)) return null;
    const column = english ? 3 : 4;
    if (phrase.includes("から") && reversedRoute(phrase, text, english)) {
      return ask("route", "出発地と到着地が逆の可能性があります。場所を分けて言い換えてください。");
    }
    const pickup = /迎えに(?:行|い[くきっ]|来|き[てま]|くる|向か)/u.test(phrase);
    const drop = /(?:まで|に|へ)(?:.{1,8}を)?(?:車で|タクシーで)?(?:送[るりっら]|連れて(?:行|い)|届[けく])/u.test(phrase) &&
      !/メール|手紙|荷物|資料|写真|メッセージ|データ|郵便|書類/u.test(phrase);
    if (pickup === drop) return null;
    const trip = english ? /\b(?:pick(?:s|ed|ing)? .{0,45}?\bup|collect(?:s|ed|ing)?|fetch|fetched|fetching|fetches|meet|met|to get (?=me|you|him|her|them|my|our|the))\b/u
      : /接(?!受|听|到通知|下来|待|送)|迎接/u;
    const delivery = english ? /\b(?:drop(?:s|ped|ping)? .{0,40}?\b(?:off|at)|tak(?:e|es|ing)|took|dr(?:ove|ives?|iving)|send|sent|bring|brought|escort(?:ed)?|(?:gave|giv\w*) (?=.{1,28} a (?:ride|lift)))\b/u
      : /送|带|载/u;
    const picked = trip.exec(text);
    const delivered = delivery.exec(text);
    if (!picked && !delivered) return null;
    const conflict = prompt => ask("transport", prompt, pickup ? pickupChoice(phrase, offer) : undefined);
    if (reversedRide(phrase, text, english, pickup ? picked : delivered)) {
      return conflict("誰が誰を送迎するかが逆の可能性があります。原文の主語と相手を確認してください。");
    }
    const route = journeyPair.test(phrase);
    const location = routeNames.exec(phrase);
    const to = english ? /\b(?:to|towards?)\s+([^.,?!]{1,42})/u : /(?:到|往|去|至|回)([^从，。]{1,10})/u;
    const place = location && places[location[1]][column];
    const afterPickup = picked ? text.slice(picked.index + picked[0].length) : "";
    const destination = to.exec(afterPickup)?.[1] || "";
    const toSchool = !english && location?.[1] === "学校" && /^[^，。]{0,10}上学/u.test(afterPickup);
    const towards = !!(picked && place && (place.test(destination) || toSchool) && !place.test(text.slice(0, picked.index)) &&
      !(english ? /\b(?:at|from)\b/u : /从|在/u).test(afterPickup));
    const request = /(?:迎えに|送って|連れて).{0,10}(?:ください|下さい|くれる|もらえ|いただけ|くれます)/u;
    if (request.test(phrase) && !/私[はが]|もらって|てほしい/u.test(phrase) &&
        (english ? /^(?:i(?:'ll| can| will| could)|(?:can|shall|may|should) i)\b.{0,30}\b(?:pick(?: up)?|drop|drive|take|bring|collect|meet) you\b/u :
          /^我(?:会|来|可以|能|去|要)?.{0,12}(?:接|送|带)[你您]/u).test(text)) {
      return conflict("自分が送迎するのか、相手にお願いするのかが逆の可能性があります。");
    }
    const lacksOrigin = !(english ? /\b(?:at|from|outside)\b/u : /从|在/u).test(text);
    const deliveryOnly = !picked && delivered && (lacksOrigin || /drop|送/u.test(delivered[0])) &&
      !(english && /\b(?:take|took) (?:the |a )?(?:bus|train|taxi|subway|car|metro)\b/u.test(text));
    if (pickup && !route && (towards || deliveryOnly)) {
      return conflict("迎えに行く場所が、送り先のように訳されています。どこで合流するのか確認してください。");
    }
    if (drop && picked && !delivered && !towards) {
      return conflict("送る先が、迎えに行く場所のように訳されています。移動の向きを言い換えてください。");
    }
    if (place && !route && !place.test(text) && Object.values(places).some(entry => entry[column].test(text))) {
      return ask("meeting", "送迎の場所が変わっていないか確認してください。", pickup ? pickupChoice(phrase, offer) : undefined);
    }
    return null;
  }

  function directPhrase(phrase, language, offer) {
    if (/^お?箸を?もう[一1]膳(?:いただけますか|もらえますか|お願いします|ください)\??$/u.test(phrase)) {
      return offer("もう一膳お願いする", "Could I have another pair of chopsticks?",
        "可以再给我一双筷子吗？", "kě yǐ zài gěi wǒ yì shuāng kuài zi ma");
    }
    const decline = /^(今日|今回|今夜)は遠慮(?:し(?:ておき)?ます|させていただきます)ね?$/u.exec(phrase);
    if (decline) {
      const [when, chinese, sound] = {
        今日: ["today", "今天", "jīn tiān"],
        今回: ["this time", "这次", "zhè cì"],
        今夜: ["tonight", "今晚", "jīn wǎn"]
      }[decline[1]];
      return offer("自分が断る", "I'll pass " + when + ", thanks.",
        chinese + "我就不了，谢谢。", sound + " wǒ jiù bù le xiè xie");
    }
    if (language === "en") return;
    const alteration = /^この(制服|シャツ|ジャケット)(?:の|は)?袖だけ(?:を)?少し短くできますか\??$/u.exec(phrase);
    if (alteration) {
      const [item, sound] = {
        制服: ["制服", "zhì fú"],
        シャツ: [language === "zh" ? "衬衫" : "襯衫", "chèn shān"],
        ジャケット: ["外套", "wài tào"]
      }[alteration[1]];
      return offer("袖だけを短くする", "", "这件" + item + "，可以只把袖子改短一点吗？",
        "zhè jiàn " + sound + " kě yǐ zhǐ bǎ xiù zi gǎi duǎn yì diǎn ma");
    }
    const board = /^黒板の下から([一二三四五六七八九1-9])行目が(?:よく)?見えません$/u.exec(phrase);
    if (board) {
      const digits = "一二三四五六七八九";
      const index = Number(board[1]) ? Number(board[1]) - 1 : digits.indexOf(board[1]);
      const spoken = ["yī","èr","sān","sì","wǔ","liù","qī","bā","jiǔ"][index];
      return offer("下から" + (index + 1) + "行目が見えない", "", "我看不清黑板上倒数第" + digits[index] + "行的字。",
        "wǒ kàn bù qīng hēi bǎn shàng dào shǔ dì " + spoken + " háng de zì");
    }
    if (/^明日は?何時に起こせばいい(?:ですか)?\??$/u.test(phrase)) {
      return offer("明日、相手を起こす時間を聞く", "", "明天我几点叫你起床？", "míng tiān wǒ jǐ diǎn jiào nǐ qǐ chuáng");
    }
    if (/^マカオ半島からタイパ(?:へ|に|まで)は?どの橋を渡るの\??$/u.test(phrase)) {
      return offer("半島からタイパへ渡る橋を聞く", "", "从澳门半岛去氹仔要过哪座桥？",
        "cóng ào mén bàn dǎo qù dàng zǎi yào guò nǎ zuò qiáo");
    }
    if (/^セナド広場の噴水の前で少し休もうよ$/u.test(phrase)) {
      return offer("噴水の前で休む", "", "我们在议事亭前地的喷泉前休息一下吧。",
        "wǒ men zài yì shì tíng qián dì de pēn quán qián xiū xi yí xià ba");
    }
    if (/^ガイドツアーは遠慮しておきます。?自分のペースで見たいので$/u.test(phrase)) {
      return offer("参加を断り、自分で見て回る", "", "谢谢，我不参加导览了，想自己慢慢看。",
        "xiè xie wǒ bù cān jiā dǎo lǎn le xiǎng zì jǐ màn màn kàn");
    }
  }

  function resolve(source, language) {
    const phrase = source.normalize("NFKC").replace(/[\s、,]/gu, "").replace(/[。.!]$/u, "");
    const offer = choices(language);
    if (phrase === "結構です" || phrase === "大丈夫です") {
      const options = [
        offer("申し出を断る", "No, thanks.", "不用了，谢谢。", "bú yòng le xiè xie"),
        offer("それで問題ないと伝える", "That works for me.", "这样就可以了。", "zhè yàng jiù kě yǐ le")
      ];
      if (phrase === "大丈夫です") options.push(offer("自分は無事だと伝える", "I'm OK.", "我没事。", "wǒ méi shì"));
      return JSON.stringify({ intent: { topic: "intent", prompt: "どの意味で伝えますか？", options } });
    }
    return JSON.stringify({ direct: directPhrase(phrase, language, offer) });
  }

  function concreteRisk(phrase, text, language, offer) {
    if (language === "en") return;
    const trimmed = phrase.replace(/[?？]$/u, "");
    const suggestion = () => directPhrase(trimmed, language, offer);
    if (/遠慮(?:し(?:ておき)?ます|させていただきます)/u.test(trimmed) && /不客气|不再客气/u.test(text)) {
      return ask("unsafe", "断る意味が逆になりそうです。", suggestion());
    }
    if (/(?:お?箸)(?:を|は)?(?:もう)?[一1]膳/u.test(trimmed) &&
        !/(?:一|1)[双对對]筷子/u.test(text)) {
      return ask("unsafe", "お箸の数を確認してください。", suggestion());
    }
    const line = /下から([一二三四五六七八九1-9])行目/u.exec(trimmed);
    if (line) {
      const digits = "一二三四五六七八九";
      const ordinal = Number(line[1]) || digits.indexOf(line[1]) + 1;
      const number = digits[ordinal - 1];
      if (!new RegExp("(?:倒数第?|从下(?:面)?往上数第?)[" + ordinal + number + "]行", "u").test(text)) {
        return ask("unsafe", "下から数えた行ですか？", suggestion());
      }
    }
    if (/(?:何時|なんじ)に起こせば/u.test(trimmed) && !/(?:叫醒|叫.{1,6}起床|喊.{1,6}起床)/u.test(text)) {
      return ask("unsafe", "相手を起こす時刻ですか？", suggestion());
    }
    if (/マカオ半島からタイパ(?:へ|に|まで)/u.test(trimmed) && !/澳门半岛.*[氹凼]仔/u.test(text.replace(/島/gu, "岛"))) {
      return ask("unsafe", "マカオ半島からタイパに向かいますか？", suggestion());
    }
    if (/セナド広場/u.test(trimmed) && !/議事亭前地|议事亭前地/u.test(text)) {
      return ask("unsafe", "セナド広場の現地表記は「議事亭前地」です。地名を確認して言い換えてください。");
    }
    if (/ガイドツアー[はを](?:遠慮|辞退|お断り)/u.test(trimmed) &&
        !/(?:不参加|不想参加|不需要导|不用导|谢绝)/u.test(text)) {
      return ask("unsafe", "自分が参加しないという意味ですか？", suggestion());
    }
  }

  function meaning(source, language, target, previous) {
    const english = language === "en";
    const text = english ? target.toLowerCase().replace(/[’‘]/gu, "'").replace(/\s+/gu, " ")
      : target.replace(/\s/gu, "").replace(/\p{Script=Han}/gu, letter => simplified[letter] || letter);
    const phrase = source.normalize("NFC").replace(/[０-９]/gu, digit => String.fromCharCode(digit.charCodeAt(0) - 0xfee0))
      .replace(/[\s、，,]/gu, "").replace(/[。.!！]$/u, "")
      .replace(/ひとり/gu, "1人").replace(/ふたり/gu, "2人").replace(/ひとつ/gu, "1つ").replace(/ふたつ/gu, "2つ")
      .replace(/[一二三四五六七八九](?=[人個つ枚皿本回駅])/gu, digit => String("一二三四五六七八九".indexOf(digit) + 1));
    const offer = choices(language);
    const risk = concreteRisk(phrase, text, language, offer);
    if (risk) return risk;
    const number = previous.topic === "amount" ||
      /(?:\d[人名]|各自|全員|各人|全体|1組)/u.test(phrase) && /(?:ずつ|づつ|につき|あたり|当たり|\d(?:回|本|枚|皿|個|つ))/u.test(phrase);
    const stop = (previous.topic === "stop" || /(?:次の(?:駅|バス停|停留所)|[1-9]駅|[1-9]つ先).{0,9}(?:下車|降り|降ろし)/u.test(phrase)) &&
      !/(?:雨|雪|ひょう|霰|階段|坂)(?:が|も|は|を)?降り/u.test(phrase);
    const invite = previous.topic === "invitation" || /(?:お誘い|招待|参加|食事|遠慮|誘って).{0,35}(?:欠席|見送|断っ|行けない|辞退|保留)/u.test(phrase);
    if (previous.topic === "mixed" || [number, stop, invite].filter(Boolean).length > 1) {
      return ask("mixed", "複数の条件があります。短い文に分け、場所や数、断り方を確認してください。");
    }
    const date = dateReview(phrase, text, english);
    if (date) return date;
    if (stop) return destination(phrase, text, english, offer, previous);
    if (number) return amount(phrase, text, english, offer, previous);
    if (invite && !/^(?:(?:今日|明日|明後日|あさって)[はも]?)?参加(?:できません|できない|しません|しない)$/u.test(phrase)) {
      return invitation(phrase, text, english, offer);
    }
    if (previous.topic === "stop" && !stop) return clear;
    return journey(phrase, text, english) || travel(phrase, text, english, offer) ||
      speakerRole(phrase, text, english) || polarity(phrase, text, english, previous);
  }

  const neutralNouns = {
    箱子: "xiāng", 孩子: "hái", 袋子: "dài", 盒子: "hé", 瓶子: "píng", 杯子: "bēi",
    桌子: "zhuō", 椅子: "yǐ", 筷子: "kuài", 勺子: "sháo", 盘子: "pán", 盤子: "pán",
    饺子: "jiǎo", 餃子: "jiǎo", 包子: "bāo", 鞋子: "xié", 帽子: "mào", 裙子: "qún",
    裤子: "kù", 褲子: "kù", 袜子: "wà", 襪子: "wà", 房子: "fáng", 被子: "bèi",
    车子: "chē", 車子: "chē", 儿子: "ér", 兒子: "ér", 本子: "běn", 样子: "yàng", 樣子: "yàng",
    镜子: "jìng", 鏡子: "jìng", 肚子: "dù", 鼻子: "bí", 橘子: "jú", 日子: "rì", 院子: "yuàn",
    袖子: "xiù", 曲子: "qǔ", 架子: "jià"
  };
  const neutralKin = {
    妈妈: ["mā", "ma"], 媽媽: ["mā", "ma"], 爸爸: ["bà", "ba"], 弟弟: ["dì", "di"],
    哥哥: ["gē", "ge"], 姐姐: ["jiě", "jie"], 妹妹: ["mèi", "mei"], 叔叔: ["shū", "shu"],
    爷爷: ["yé", "ye"], 爺爺: ["yé", "ye"], 奶奶: ["nǎi", "nai"], 姑姑: ["gū", "gu"], 舅舅: ["jiù", "jiu"]
  };
  const pedestrianWays = [
    [/^[桥橋]/u, ["qiáo"]], [/^天[桥橋]/u, ["tiān", "qiáo"]], [/^[陆陸][桥橋]/u, ["lù", "qiáo"]],
    [/^道(?!歉)/u, ["dào"]], [/^[横橫]道/u, ["héng", "dào"]], [/^通道/u, ["tōng", "dào"]],
    [/^步道/u, ["bù", "dào"]], [/^隧道/u, ["suì", "dào"]], [/^地道/u, ["dì", "dào"]],
    [/^地下道/u, ["dì", "xià", "dào"]], [/^地下通道/u, ["dì", "xià", "tōng", "dào"]]
  ];

  const vacancy = /(?:第[一二三四五六七八九十]{1,3}[层層]|座位)[还還]?空[着著](?:[哦呢吧吗嗎啊]|的[话話])?$/u;

  function pronunciation(han, before, after, matchesFromPrevious) {
    if (/[屉屜]/u.test(han) && before.endsWith("抽") && matchesFromPrevious("chōu", "tì")) return "ti";
    if (han === "不" && /[对對]$/u.test(before) && after.startsWith("起") &&
        matchesFromPrevious("duì", "bù", "qǐ")) return "bu";
    if (han === "空" && /^[着著]/u.test(after) && vacancy.test(before + han + after)) return "kòng";
    if (/[着著]/u.test(han) && before.endsWith("空") && vacancy.test(before + han + after)) return "zhe";
    if (/[还還]/u.test(han) && /已[经經]$/u.test(before) && /^了(?:[吗嗎吧]?|没有|沒有)$/u.test(after)) return "huán";
    if (/[还還]/u.test(han)) {
      if (after.startsWith("空") && vacancy.test(before + han + after)) return "hái";
      if (/[把将](?:借[来到]?的\p{Script=Han}{0,2})?(?:雨?伞|书|钥匙|门卡|房卡|外套)$/u.test(before) &&
          /^[给到](?:前台|接待处)[哦吧吗啊了]?$/u.test(after)) return "huán";
      if (/(?:外套|雨[伞傘]|[书書]|[钥鑰]匙|[门門]卡|房卡|卡片)$/u.test(before) &&
          /^了[吗嗎]?$/u.test(after)) return "huán";
      if (/要$/u.test(before) && /^[给給][谁誰][呢啊]?$/u.test(after)) return "huán";
      if (!/[归歸交返退奉偿償]$/u.test(before) && /^借[着著]/u.test(after)) return "hái";
    }
    if (/[长長]/u.test(han) && /(?:白天|夜晚|晚上|[时時][间間])比(?:去年|昨天|前天|以前|之前)$/u.test(before) &&
        /^(?:了|一些|一点|一點)?$/u.test(after)) return "cháng";
    if (han === "数" || han === "數") {
      if (/倒$/u.test(before) && /^第/u.test(after)) return "shǔ";
      if (/[从從][前后後左右上下](?:[边邊面端])?(?:(?:向|往)[前后後左右上下])?$/u.test(before) &&
          /^(?:起?第|[一二两兩三四五六七八九十]+[个人個位行排座])/u.test(after)) return "shǔ";
    }
    if (han === "行" && /第[一二三四五六七八九十]$/u.test(before) &&
        /^(?:的字|文字|小字|字|[标標][题題])/u.test(after)) return "háng";
    if (/[么麼麽]/u.test(han) && /[什甚]$/u.test(before) && matchesFromPrevious("shén", "mó")) return "me";
    if (han === "子" && !/^(?:[女供孙孫弟宫宮弹彈]|公司)/u.test(after)) {
      const stem = neutralNouns[before.slice(-1) + han];
      if (stem && matchesFromPrevious(stem, "zǐ")) return "zi";
      if ((/[电電]$/u.test(before) && matchesFromPrevious("diàn", "zi")) ||
          (before.endsWith("原") && matchesFromPrevious("yuán", "zi")) ||
          (/[种種]$/u.test(before) && matchesFromPrevious("zhǒng", "zi"))) return "zǐ";
    }
    if (before.endsWith(han) && !before.endsWith(han + han) && !after.startsWith(han)) {
      const kin = neutralKin[han + han];
      const milk = han === "奶" && (/[牛羊酸鲜鮮豆]奶$/u.test(before) || /^[茶粉酪油糖瓶牛昔]/u.test(after));
      if (kin && !milk && matchesFromPrevious(kin[0], kin[0])) return kin[1];
    }
    if (han === "行" && before.endsWith("人")) {
      for (const [pattern, ending] of pedestrianWays) {
        if (pattern.test(after) && (matchesFromPrevious("rén", "xíng", ...ending) ||
            matchesFromPrevious("rén", "háng", ...ending))) return "xíng";
      }
    }
    if (han === "行" && before.endsWith("改") && /^(?:$|了|做|去|当|當|从事|從事)/u.test(after) &&
        (matchesFromPrevious("gǎi", "háng") || matchesFromPrevious("gǎi", "xíng"))) return "háng";
    if (/[车車]/u.test(han) && /(?:修|洗|租|停|换|換|叫|等|搭|骑|騎|乘|坐)$/u.test(before) &&
        !/^(?:手|马|馬|炮|砲|卒|象|士|将|將)/u.test(after)) return "chē";
    if (han === "了") {
      if (/^(?:解|不起|结|結|断|斷)/u.test(after) || /(?:不|受|吃|做|走|等|跑|忍|买|買|喝|承受|承擔|承担)得$/u.test(before) ||
          /(?:去|来|來|吃|喝|做|走|等|用|受|忍|忘|到|办|辦|回|看|听|聽|说|說|买|買|坐|开|開|住|睡|改|动|動|写|寫|帮|幫|免|少|大|得)不$/u.test(before)) return "liǎo";
      if (/(?:去|来|來|吃|做|受|办|辦)不了$/u.test(before) && !after) return "le";
    }
    if (han === "得") {
      if (/[来來]$/u.test(before) && after.startsWith("及")) return "de";
      if (/(?:[讲講]解|[弹彈]|演奏)$/u.test(before) && /^(?:非常|很|太|真|比[较較])/u.test(after)) return "de";
      if (/(?:也|都|[现現]在|明天|今天|我|你|他|她)$/u.test(before) && /^(?:早起|跑去|跑到)/u.test(after)) return "děi";
      if (/[忙累好冷热熱快慢疼痛高兴興怕急美]$/u.test(before) && /^不得了/u.test(after)) return "de";
      if (/[写寫说說讲講看听聽做画畫跑走玩吃睡读讀唱打学學过過练練跳翻译譯]$/u.test(before) &&
          /^(?:挺|相[当當]|特[别別]|真|太|好|比[较較]|清楚|明白|懂|[对對]|流利|漂亮|很|多|更|不[错錯好])/u.test(after)) return "de";
      if (/[受吃做走等跑忍买買喝]$/u.test(before) && /^了/u.test(after)) return "de";
      if (/^了(?:[奖獎病分]|感冒|第|冠[军軍])/u.test(after)) return "dé";
    }
    if (han === "行" && /(?:最[后後]|倒[数數]第?|第|前|每|[这這那])(?:[一二三四五六七八九十两兩]+)$/u.test(before) &&
        /^(?:$|字|的|是|有|[签簽填写寫印改空]|[内內]|[开開]始|代[码碼]|[数數]据)/u.test(after)) return "háng";
    if (/[处處]/u.test(han) && /(?:寄存|寄物|存包|入口|出[发發]|[报報]到|[询詢][问問]|[兑兌][换換]|[领領]取)$/u.test(before) &&
        !/^(?:理|置|[罚罰]|分)/u.test(after)) return "chù";
    if (han === "只" && /^(?:在|准|允[许許]|[许許]|限|需|收[现現]金)/u.test(after) &&
        !/[0-9一二三四五六七八九十两兩这這那哪几幾每多]$/u.test(before)) return "zhǐ";
  }

  const fourthTone = new Map(Object.entries({
    去: "qù", 是: "shì", 会: "huì", 會: "huì", 要: "yào", 用: "yòng", 在: "zài",
    过: "guò", 過: "guò", 对: "duì", 對: "duì", 见: "jiàn", 見: "jiàn",
    怕: "pà", 太: "tài", 够: "gòu", 夠: "gòu", 再: "zài", 必: "bì"
  }));

  function spokenNegative(letters, index, current, next) {
    const following = letters[index + 1];
    if (current?.sound !== "bù" || !next || fourthTone.get(following) !== next.sound ||
        !/^\s+$/u.test(current.gap)) return false;
    const previous = letters[index - 1];
    return !previous || (previous !== following && /[我你您他她它们們就先也都还還再才却卻真并並天次晚请請]/u.test(previous));
  }

  function pinyin(source, language, target, raw, original) {
    if (!original || (!original.text && !original.uncertain.length)) return original;
    const resolved = new Map();
    let position = 0;
    let tokens;
    function tokenAt(index) {
      if (!tokens) {
        const latin = raw.normalize("NFC").toLowerCase();
        tokens = Array.from(latin.matchAll(/(\p{Letter}+)(\P{Letter}*)/gu), ([, sound, gap]) => ({ sound, gap }));
      }
      return tokens[index];
    }
    function matchesFromPrevious(...sounds) {
      return sounds.every((sound, offset) => {
        const token = tokenAt(position - 1 + offset);
        return token && token.sound === sound && (offset === sounds.length - 1 || !/[^\s'’-]/u.test(token.gap));
      });
    }
    const normalized = target.normalize("NFC");
    const masked = normalized.replace(/\p{Script=Han}+/gu, clause => {
      const letters = Array.from(clause);
      return letters.map((han, index) => {
        const negative = han === "不" && spokenNegative(letters, index, tokenAt(position), tokenAt(position + 1));
        const sound = negative ? "bú" : pronunciation(han, letters.slice(Math.max(0, index - 8), index).join(""),
          letters.slice(index + 1, index + 7).join(""), matchesFromPrevious);
        if (sound) resolved.set(position, sound);
        position++;
        return sound && original.uncertain.includes(han) ? "某" : han;
      }).join("");
    });
    if (!resolved.size || (!original.text && masked === normalized)) return original;
    const aligned = original.text ? original : JSON.parse(base.review(source, language, masked, raw)).reading;
    if (!aligned.text) return original;
    let changes = 0;
    let cursor = 0;
    const text = aligned.text.replace(/\p{Letter}+/gu, token => {
      const syllable = resolved.get(cursor) || token;
      if (tokenAt(cursor++).sound !== syllable) changes++;
      return syllable;
    });
    return { text, changes, uncertain: [] };
  }

  const contrasts = [
    ["支払いと返金", /返金|払い戻/u, /支払/u,
      /\b(?:refund\w*|money back|pay\w* back)\b/u, /\b(?:pay|paid|payment)\b/u, /退款|退[钱錢費费]/u, /付款|付[钱錢費费]|支付/u],
    ["締め切り", /延長|延ばし|延ばせ/u, /短縮|短くし|早めて/u,
      /\b(?:extend\w*|extension|lengthen\w*)\b/u, /\bshorten\w*\b/u, /延[长長]|延[期后後]/u, /[缩縮]短|提前/u],
    ["提出と受取", /提出|出してき/u, /受け取|受取/u,
      /\b(?:submit\w*|hand\w* in|turn\w* in)\b/u, /\b(?:receive\w*|pick\w* up|collect\w*)\b/u, /提[交呈]|上[缴繳交]/u, /[领取領]取|接收|收到/u],
    ["授業の有無", /休講|授業がな|授業はありま?せん/u, /通常授業|授業があり|授業を行/u,
      /\b(?:no class(?:es)?|cancel[le]\w*)\b/u, /\b(?:as usual|as scheduled|will be held)\b/u, /停[课課]|不上[课課]|[没沒]有[课課]/u, /照常|如期/u],
    ["使用できるか", /利用可能|使用可能|使えます(?:。|$)/u, /利用不可|使用禁止|使えません/u,
      /\b(?:available|permitted|allowed)\b/u, /\b(?:unavailable|forbidden|prohibited|out of order)\b/u, /可以使用|可用/u, /禁止使用|不得使用|[无無]法使用/u],
    ["要否", /必要です|必須|しなければなりません|しないといけません/u,
      /不要|任意|なくてもいい|なくても大丈夫|必要は(?:ない|ありません)/u,
      /\b(?:mandatory|compulsory|must|have to)\b/u, /\b(?:optional|unnecessary|needn't|no need|not (?:required|mandatory|compulsory)|don't have to)\b/u,
      /必[须須]|一定要|[强強]制/u, /不用|不必|不需要|[无無]需|自[愿願]|可[选選]/u],
    ["許可と禁止", /してもいいです[。!！]?$|しても大丈夫です[。!！]?$|許可されています/u, /禁止|してはいけ/u,
      /\b(?:may|allowed|permitted)\b/u, /\b(?:forbidden|prohibited|banned)\b/u, /允[许許]|可以/u, /不得|禁止|[严嚴]禁/u],
    ["増減", /増や|増え|値上げ/u, /減ら|減っ|値下げ/u,
      /\b(?:rise|rose|increas\w*|went up)\b/u, /\b(?:drop\w*|fell|decreas\w*|went down)\b/u, /增加|增[长長]|上[涨漲]/u, /[减減]少|下降|下跌/u],
    ["同意と反対", /賛成|同意し/u, /反対です|反対し/u,
      /\b(?:agree|in favor|in favour)\b/u, /\b(?:disagree|against|oppose\w*)\b/u, /[赞贊]成|同意/u, /反[对對]/u],
    ["返却と借用", /返却|返しに|返してき|返します/u, /借りに|借ります|借りたい/u,
      /\b(?:return\w*|give.{1,30}back)\b/u, /\bborrow\w*\b/u, /[归歸][还還]|[还還][书書给給]/u, /借[书書用入]/u],
    ["「以上」と「以下」", /以上|少なくとも|最低でも/u, /以下|最大でも|多くても/u,
      /\b(?:at least|minimum|no less than)\b/u, /\b(?:at most|maximum|no more than)\b/u, /以上|至少|最少/u, /以下|至多|最多/u],
    ["前払いと後払い", /前払い|先払い|先に払/u, /後払い|あとで払|後で払/u,
      /\b(?:in advance|up front|upfront|prepay\w*)\b/u, /\b(?:pay later|afterward[s]?)\b/u, /[预預]付|先付/u, /[后後]付|再付/u],
    ["前後", /あと[0-9一二三四五六七八九十]+(?:分|時間|日)|(?:分|時間|日)後に/u, /(?:分|時間|日)前に/u,
      /\bin (?:\d+|\w+) (?:minutes?|hours?|days?)\b/u, /\bago\b/u, /再[過过]|[分时時天][鐘钟]?[后後]/u, /[分时時天][鐘钟]?前/u],
    ["休みと出勤", /休み|休日|休暇/u, /出勤|仕事の日/u, /\b(?:off today|day off|holiday)\b/u,
      /\b(?:on duty|at work|working today)\b/u, /休息|休假/u, /上班|出勤/u],
    ["渡す相手", /私にだけ|私だけに/u, /私以外|私を除/u, /\b(?:only|just) (?:to )?me\b|\bto me only\b/u,
      /\b(?:except|but|excluding) me\b/u, /只[发送給给传發送傳]+我/u, /除了?我|我以外/u],
    ["掲載と撤去", /貼[っりる]|掲示して/u, /剥が|はがし|取り下げ/u, /\b(?:post|put .{0,60}up)\b/u,
      /\b(?:remove|take .{0,60}down)\b/u, /[贴貼]|[张張][贴貼]/u, /撕下|取下|撤[掉下]/u],
    ["左右", /左(?:側|手|に|へ|折|の)/u, /右(?:側|手|に|へ|折|の)/u, /\bleft\b/u, /\bright\b/u, /左/u, /右/u],
    ["上下", /上が|上って|昇っ|上の階/u, /下が|下りて|降りて|下の階/u,
      /\b(?:up|upstairs|ascend)\b/u, /\b(?:down|downstairs|descend)\b/u, /上[楼樓去来來]|往上/u, /下[楼樓去来來]|往下/u],
    ["出入口", /入口|入り口/u, /出口/u, /\bentrance\b/u, /\bexit\b/u, /入口/u, /出口/u],
    ["出入口", /裏門|裏口|裏側/u, /正門|正面|表側/u,
      /\b(?:rear|back) (?:gate|door|entrance|side)\b/u, /\b(?:front|main) (?:gate|door|entrance|side)\b/u,
      /[后後][门門面]/u, /正[门門面]|前[门門面]/u],
    ["出発と到着", /出発|出航|発車/u, /到着|着きま/u,
      /\b(?:depart\w*|leaves?|leaving)\b/u, /\b(?:arriv\w*|gets? there)\b/u, /出发|出發|启程|開出|开出/u, /到达|到達|抵[达達]/u],
    ["乗車と降車", /に乗(?:り|る|って)/u, /降り(?:る|ます|たい|て)/u,
      /\b(?:get(?:ting)? on|board(?:ing)?)\b/u, /\bget(?:ting)? off\b/u, /上[车車船]|搭乘/u, /下[车車船]/u],
    ["開く・閉じる", /開[けくき]|開店|開館|開門/u, /閉[めじま]|閉店|閉館|閉門/u,
      /\bopen(?:s|ing)?\b/u, /\b(?:close[sd]?|closing|shut)\b/u, /开门|開門|开放|開放|打开|打開/u, /关门|關門|关上|關上|关闭|關閉/u],
    ["強弱", /弱[くめ]|小さ[くめ]|音量を下/u, /強[くめ]|大き[くめ]|音量を上/u,
      /\b(?:lower|weaker|quieter|turn (?:it )?down)\b/u, /\b(?:higher|stronger|louder|turn (?:it )?up)\b/u,
      /[调調]低|[调調]弱|弱一|小一点|小一點/u, /[调調]高|[调調]强|[调調]強|[強强]一|大一点|大一點/u],
    ["片面と両面", /片面/u, /両面/u, /\b(?:single[- ]sided|one side)\b/u, /\b(?:double[- ]sided|both sides)\b/u,
      /[单單]面/u, /[双雙两兩]面/u],
    ["加入と退出", /(?:群|グループ|チャット|部活|チーム).{0,12}(?:入れ|入り|加え)/u,
      /(?:群|グループ|チャット|部活|チーム).{0,12}(?:抜け|外し|退会)/u,
      /\b(?:add|join|include)\b/u, /\b(?:remove|leave|quit)\b/u, /拉进|拉進|加[入进進]|进群|進群/u, /移出|退[出群]|[删刪]除/u],
    ["前後", /(?:の前に|する前|てからではなく|手前で|前で降り)/u, /(?:の後に|した後|過ぎてから|を過ぎたら)/u,
      /\bbefore\b/u, /\bafter\b/u, /之前|以前|前先/u, /之[后後]|以[后後]|[过過]了/u],
    ["時刻の前後", /(?:時|分|日)(?:より)?(?:前に|前まで|以前|早く|早め)|前倒し/u, /(?:時|分|日)(?:より)?(?:以降|あと|後に|遅く|遅らせ)|後ろ倒し/u,
      /\b(?:early|earlier|before|ahead of)\b/u, /\b(?:late|later|after|postpone\w*)\b/u, /以前|之前|提前|提早/u, /以[后後]|之[后後]|延[后後]|推[迟遲]/u],
    ["午前と午後", /午前|朝(?:の|から)?[0-9一二三四五六七八九十]/u, /午後|夜(?:の|から)?[0-9一二三四五六七八九十]/u,
      /\ba\.?m\.?(?:\s|$|[,!?.])|\bmorning\b/u, /\bp\.?m\.?(?:\s|$|[,!?.])|\b(?:afternoon|evening|tonight)\b/u,
      /早上|上午|清晨/u, /下午|晚上|夜里|夜裡/u],
    ["今月と来月", /今月/u, /来月/u, /\bthis month\b/u, /\bnext month\b/u, /本月|[这這][个個]月/u, /下[个個]?月/u],
    ["今週と来週", /今週/u, /来週/u, /\bthis (?:week|weekend)\b/u, /\bnext (?:week|weekend)\b/u, /本[周週]|[这這][周週]/u, /下[周週]/u],
    ["兄と弟", /(?:^|[のはとがを])兄(?:さん|ちゃん)?(?:の|に|が|は|と|を|です|から|へ)/u, /(?:^|[のはとがを])弟(?:の|に|が|は|と|を|です|から|へ)/u,
      /\b(?:older|elder|big) brother\b/u, /\b(?:younger|little) brother\b/u, /哥哥|我哥/u, /弟弟|我弟/u],
    ["姉と妹", /(?:^|[のはとがを])姉(?:さん|ちゃん)?(?:の|に|が|は|と|を|です|から|へ)/u, /(?:^|[のはとがを])妹(?:の|に|が|は|と|を|です|から|へ)/u,
      /\b(?:older|elder|big) sister\b/u, /\b(?:younger|little) sister\b/u, /姐姐|我姐/u, /妹妹|我妹/u],
    ["行き先", /空港/u, /フェリー(?:乗り場|ターミナル)|船着き場/u,
      /\bairport\b/u, /\bferry (?:terminal|pier|port)\b/u, /[機机][場场]/u, /[碼码][頭头]|渡[輪轮]站/u],
    ["早くと遅く", /(?:いつも|予定|普段)より(?:少し|ちょっと)?早/u, /(?:いつも|予定|普段)より(?:少し|ちょっと)?遅/u,
      /\bearlier\b/u, /\blater\b/u, /比.{1,8}早|提早|提前/u, /比.{1,8}晚|延[遲迟後后]/u],
    ["位置", /の向かい(?:側|に|です)/u, /の(?:すぐ)?隣(?:に|です)/u,
      /\b(?:across from|opposite)\b/u, /\b(?:next door to|next to|right beside)\b/u, /[對对]面/u, /隔壁|旁[邊边]/u],
    ["行き先", /マカオ|澳門/u, /香港/u, /\bmaca[ou]\b/u, /\bhong kong\b/u, /澳[门門]/u, /香港/u],
    ["父と母", /(?:^|[のはとがを])父(?:の|に|が|は|と|を|です|から|へ)/u, /(?:^|[のはとがを])母(?:の|に|が|は|と|を|です|から|へ)/u,
      /\b(?:dad|father)\b/u, /\b(?:mom|mum|mother)\b/u, /爸爸|我爸|父[亲親]/u, /[妈媽]{2}|我[妈媽]|母[亲親]/u],
    ["支払方法", /現金/u, /クレジットカード|カード払/u, /\bcash\b/u, /\b(?:credit|debit) card\b/u, /[现現]金/u, /信用卡|刷卡/u],
    ["貸す人と借りる人", /私[がは].{0,20}貸(?:し|す)/u, /私[がは].{0,20}借り/u,
      /\bi (?:lent|lend|loaned)\b/u, /\b(?:i borrowed|lent me|loaned me)\b/u, /我借[给給]|我把.{1,8}借[给給]/u, /借[给給]我|我[向跟].{1,6}借/u]
  ];

  const numeric = "零一二三四五六七八九";
  const words = "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty".split(" ");

  function numbers(text, english) {
    const normalized = text.replace(/[两兩]/gu, "二");
    const tokens = normalized.match(english ? /\d+|\b[a-z]+\b/gu : /\d+|[零一二三四五六七八九十百]+/gu) || [];
    const values = [];
    for (const token of tokens) {
      if (/^\d+$/u.test(token)) values.push(Number(token));
      else if (english) {
        const value = words.indexOf(token);
        if (value >= 0) values.push(value);
      } else if (token.length === 1 && numeric.includes(token)) values.push(numeric.indexOf(token));
      else if (/^[一二三四五六七八九]?十[一二三四五六七八九]?$/u.test(token)) {
        const [tens, units] = token.split("十");
        values.push(10 * (tens ? numeric.indexOf(tens) : 1) + (units ? numeric.indexOf(units) : 0));
      } else if (/^[一二三四五六七八九]?百$/u.test(token)) values.push(token === "百" ? 100 : 100 * numeric.indexOf(token[0]));
    }
    return values;
  }

  function correctedHour(phrase, text) {
    const change = /([0-9一二三四五六七八九十零]+)時(?:では|じゃ)なくて?(?:午前|午後)?([0-9一二三四五六七八九十零]+)時(?!間|点|代)/u.exec(phrase);
    if (!change) return;
    const [oldHour] = numbers(change[1], false);
    const [newHour] = numbers(change[2], false);
    if (!(oldHour <= 23 && newHour <= 23) || oldHour === newHour) return;
    const parts = contrast(text.replace(/\s/gu, ""), false);
    function hourIn(fragment) {
      const hours = Array.from(fragment.matchAll(/([0-9零一二三四五六七八九十两兩]+)(?:点|點|时|時)(?!间|間|候)/gu));
      if (hours.length === 1) return numbers(hours[0][1], false)[0];
    }
    const rejected = parts && hourIn(parts.no);
    const chosen = parts && hourIn(parts.yes);
    if (rejected === newHour && chosen === oldHour) {
      return ask("unsafe", "訂正前と訂正後の時刻が逆になっています。正しい時刻だけで言い換えてください。");
    }
    if (rejected !== oldHour || chosen !== newHour) {
      return ask("time", "どちらの時刻が正しいか、訳文で確認してください。");
    }
  }

  function anchorRisk(source, language, target) {
    const phrase = source.normalize("NFKC").replace(/\s/gu, "");
    const english = language === "en";
    const text = target.normalize("NFKC").toLowerCase().replace(/[‘’]/gu, "'");
    if (!english) {
      const time = correctedHour(phrase.replace(/[、,]/gu, ""), text);
      if (time) return time;
    }
    if (/[\u3041-\u3096]{2,}/u.test(phrase) &&
        (phrase === text.replace(/\s/gu, "") || /(?:でした|ています|ません|ください|でしょう|ですか)[。？！!?]?$/u.test(text))) {
      return ask("language", "日本語が訳に残っています。言い換えてもう一度翻訳してください。");
    }
    const permission = /[てで]も(?:いい|よろしい|大丈夫です)(?:です)?か[?？。]?$|私が.{1,30}(?:しましょうか|しますか)[?？。]?$/u;
    const request = /(?:て|[んい]で)(?:いただけ|もらえ|くれ|下さい|ください)(?:ます|ません)?(?:か)?[?？。!！]?$/u;
    const listener = english
      ? /^(?:please |(?:could|would|can|will) you )(?!(?:please )?(?:mind (?:if|me)|let me|allow me|tell me if|say if|be able to let me))/u
      : /^(?:[请請]你|你能|您能|你可以|您可以|麻[烦煩]你)(?![让讓]|允[许許])/u;
    const speaker = english ? /^(?:may|can|could|shall|should) i (?!ask|have|get|trouble|request|count on|leave .{1,15} with you)/u
      : /^(?:我可以|我能|我[来來])(?!.{0,6}(?:[请請]|麻[烦煩]|[让讓]|拜[托託]))/u;
    if ((permission.test(phrase) && listener.test(text)) ||
        (request.test(phrase) && !/させて|してもらって|教えて|いただいて/u.test(phrase) && speaker.test(text))) {
      return ask("role", "自分がすることか、相手にお願いすることかを確認してください。");
    }
    const side = (value, left, right) => Number(left.test(value)) - Number(right.test(value));
    for (const [topic, first, second, left, right, other, reverse] of contrasts) {
      const original = side(phrase, first, second);
      if (!original || /(?:なく|ません|ない)(?:て|で|です|[。？?！!]|$)/u.test(phrase) && topic !== "要否") continue;
      if (english ? /\b(?:not|never)\s+(?:be |a )?(?:available|permitted|allowed|prohibited|closed|open|working|in favor|against|optional)\b/u.test(text)
        : /不(?:能使用|可以|允[许許]|[赞贊]成|反[对對]|同意|必[须須])/u.test(text)) continue;
      if (original * side(text, english ? left : other, english ? right : reverse) < 0) {
        return ask("opposite", topic + "の向きが変わっていないか、原文と照らして確認してください。");
      }
    }
    const decline = /やめと[きく]|やめてお[きく]|やめます|要りません|いりません|不要です|なくていいです|無理(?:です|なん|だ|かも|[。！!]|$)/u;
    const negative = english
      ? /\b(?:no|not|never|skip|pass|decline|impossible|unable|cannot|unavailable|without|unnecessary)\b|n't\b/u
      : /[不没沒别別勿无無難难]|免了|算了|做不到|办不到|辦不到/u;
    const initial = text.split(/[,，。!?！？;；]/u)[0];
    if (decline.test(phrase) && (!negative.test(text) ||
        (/^(?:[^、。]+)(?:は|が)(?:要りません|いりません|不要です)/u.test(phrase) &&
        (english ? /\b(?:i need|i'd like|please give me)\b/u : /[给給]我|我需要|我想要/u).test(initial) && !negative.test(initial)))) {
      return ask("negation", "断りや「必要ない」という意味が逆になっていないか確認してください。");
    }
    if (/私(?:では|じゃ)なく/u.test(phrase) &&
        (english ? /^i (?:\w{2,})\b.+\bnot (?!me\b)/u : /^我(?!不|没|沒).+不是(?!我)/u).test(text)) {
      return ask("role", "「私ではない」という意味と、誰が行うのかを確認してください。");
    }
    if (/(?:[0-9一二三四五六七八九十百]+)(?:枚|個|人|名|杯|本|つ|冊|回|皿|袋|ドル|円|元|[匹台泊])/u.test(phrase) &&
        !/\d[.,]\d|[時分週年月]|(?:約|以上|以下|半分|割引)/u.test(phrase)) {
      const given = numbers(phrase, false);
      const translated = numbers(text, english);
      if (given.length && translated.length && given.some(number => !translated.includes(number)) &&
          translated.some(number => !given.includes(number))) {
        return ask("amount", "訳文の数量・金額が原文と合っているか確認してください。");
      }
    }
    return clear;
  }

  function clockReading(target, raw) {
    const hours = [...target.matchAll(/[0-9０-９]+/gu)];
    const sounds = [...raw.matchAll(/[0-9０-９]+/gu)];
    if (!hours.length || hours.length > 2 || hours.length !== sounds.length) return;
    const han = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十"];
    const latin = ["líng", "yī", "èr", "sān", "sì", "wǔ", "liù", "qī", "bā", "jiǔ", "shí"];
    let text = target;
    let reading = raw;
    for (let index = hours.length - 1; index >= 0; index--) {
      const hour = hours[index], sound = sounds[index];
      const digits = hour[0].normalize("NFKC");
      const prefix = target.slice(0, hour.index);
      const before = raw.slice(0, sound.index);
      const suffix = target.slice(hour.index + hour[0].length);
      const after = raw.slice(sound.index + sound[0].length);
      if (!/^(?:[0-9]|1[0-9]|2[0-3])$/u.test(digits) || sound[0].normalize("NFKC") !== digits ||
          !/(?:^|[，,。；;、是到在从從下午晚上早约約]|改成|改为|改為)$/u.test(prefix) ||
          !/^[点點](?:$|[，,。？?！!半整钟鐘见見集开開始出到以左前后後吧吗嗎呢再])/u.test(suffix) ||
          !/^\s*diǎn(?!\p{Letter})/iu.test(after) ||
          [...prefix.matchAll(/\p{Script=Han}/gu)].length !== [...before.matchAll(/\p{Letter}+/gu)].length) return;
      const value = Number(digits);
      const parts = value < 10 ? [value] : value < 20 ? [10] : [2, 10];
      if (value >= 10 && value % 10) parts.push(value % 10);
      text = prefix + parts.map(part => han[part]).join("") + text.slice(hour.index + hour[0].length);
      reading = before + " " + parts.map(part => latin[part]).join(" ") + " " + reading.slice(sound.index + sound[0].length);
    }
    return { text, reading: reading.replace(/\s+/gu, " ").trim() };
  }

  function numberedReading(target, raw) {
    if (/[0-9０-９][点點]/u.test(target)) return clockReading(target, raw.normalize("NFC"));
    const number = target.match(/[0-9０-９]+/gu);
    const digits = raw.match(/[0-9０-９]+/gu);
    if (number?.length !== 1 || digits?.length !== 1) return;
    const numeral = number[0].normalize("NFKC");
    if (!/^[1-9]\d?$/u.test(numeral) || digits[0].normalize("NFKC") !== numeral) return;
    const [prefix, suffix] = target.split(number[0]);
    const [latin, following] = raw.normalize("NFC").split(digits[0]);
    if (prefix.endsWith("第") && suffix.startsWith("层")) {
      if (!/(?:^|\P{Letter})dì\s*$/iu.test(latin) || !/^\s*céng(?!\p{Letter})/iu.test(following)) return;
    } else if (number[0] !== numeral || digits[0] !== numeral || !/^分[钟鐘]/u.test(suffix) ||
               /[.．,，:：+-]$/u.test(prefix)) return;
    if (Array.from(prefix.matchAll(/\p{Script=Han}/gu)).length !== Array.from(latin.matchAll(/\p{Letter}+/gu)).length) return;
    const value = Number(numeral);
    const units = ["", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十"];
    const sounds = ["", "yī", "èr", "sān", "sì", "wǔ", "liù", "qī", "bā", "jiǔ", "shí"];
    const indices = [];
    if (value >= 20) indices.push(Math.floor(value / 10));
    if (value >= 10) indices.push(10);
    if (value % 10) indices.push(value % 10);
    const spoken = indices.map(index => sounds[index]).join(" ");
    const reading = raw.replace(digits[0], " " + spoken + " ").replace(/\s+/gu, " ").trim();
    if (reading.length > 4096) return;
    return {
      text: target.replace(number[0], indices.map(index => units[index]).join("")),
      reading
    };
  }

  function review(source, language, target, rawReading) {
    const { reading, ...previous } = JSON.parse(base.review(source, language, target, rawReading));
    let decision = meaning(source, language, target, previous);
    if (!decision.topic) decision = anchorRisk(source, language, target);
    const numbered = language !== "en" && numberedReading(target, rawReading);
    if (numbered) {
      const adjusted = JSON.parse(base.review(source, language, numbered.text, numbered.reading)).reading;
      return JSON.stringify({ ...decision, reading: pinyin(source, language, numbered.text, numbered.reading, adjusted) });
    }
    return JSON.stringify({ ...decision, reading: pinyin(source, language, target, rawReading, reading) });
  }

  return Object.freeze({ review, resolve });
})
