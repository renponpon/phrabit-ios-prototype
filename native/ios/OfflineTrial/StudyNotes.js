(function () {
  "use strict";

  const languages = ["en", "zh", "traditional"];
  const lessons = new Map();
  const none = JSON.stringify({ usage: "", reply: null, replyJapanese: null, confidence: "none" });

  function normalize(text) {
    return text.normalize("NFC").trim()
      .replace(/[０-９]/gu, digit => String.fromCharCode(digit.charCodeAt(0) - 0xfee0))
      .replace(/’/gu, "'").replace(/？/gu, "?").replace(/。/gu, ".").replace(/[、，]/gu, ",")
      .replace(/[ 　]+/gu, " ").replace(/ *([,.]) */gu, "$1").replace(/ *([?!！])$/u, "$1")
      .replace(/[.!！]$/u, "").toLowerCase();
  }

  function variants(phrases) {
    const keys = new Set();
    for (const phrase of phrases.split("|")) {
      if (!phrase) continue;
      const key = normalize(phrase);
      keys.add(key);
      if (key.endsWith("?") && !/(?:元気|いい|くれる|もらえる|ない)\?$/u.test(key)) keys.add(key.slice(0, -1));
    }
    return keys;
  }

  function expand(words, patterns) {
    return words.split("|").flatMap(word => patterns.map(pattern => pattern.replace("～", word))).join("|");
  }

  function add(sources, english, simplified, traditional, usage, reply) {
    const lesson = { targets: [english, simplified, traditional].map(variants), usage, reply };
    for (const source of variants(sources)) {
      if (!lessons.has(source)) lessons.set(source, []);
      lessons.get(source).push(lesson);
    }
  }

  function describe(index, usage, reply) {
    const note = typeof usage === "string" ? usage : usage[index];
    return JSON.stringify({
      usage: reply ? note + "（返答は練習用の作例です）" : note,
      reply: reply ? reply[index] : null,
      replyJapanese: reply ? reply[3] : null,
      confidence: reply ? "matched" : "hint"
    });
  }

  const check = ["Let me check.", "我查一下。", "我查一下。", "確認しますね。"];
  const allow = ["Sure, no problem.", "可以，没问题。", "可以，沒問題。", "いいですよ、問題ありません。"];
  const repeat = ["Sure, I'll say it again.", "好，我再说一遍。", "好，我再說一遍。", "はい、もう一度言いますね。"];
  const slow = ["Sure, I'll slow down.", "好，我说慢一点。", "好，我說慢一點。", "はい、少しゆっくり話しますね。"];
  const accept = ["Sounds good!", "好啊！", "好啊！", "いいですね！"];

  const phrases = [];
  function prepare(source, english, chinese, traditional, reading, usage, reply) {
    add(source, english, chinese, traditional, usage, reply);
    phrases.push([english, chinese, traditional].map((text, index) => ({
      source, language: languages[index], text, reading: index === 0 ? null : reading,
      note: JSON.parse(describe(index, usage, reply))
    })));
  }

  prepare("この授業は途中からでも参加できますか？", "Can I join this class partway through?",
    "这节课可以中途参加吗？", "這節課可以中途參加嗎？", "zhè jié kè kě yǐ zhōng tú cān jiā ma",
    "授業が始まったあとに参加してよいか、先生や受付に聞く表現です。", allow);
  prepare("学生証をなくしたので、再発行をお願いします。", "I lost my student ID. Could I get a replacement?",
    "我把学生证弄丢了，请帮我补发。", "我把學生證弄丟了，請幫我補發。", "wǒ bǎ xué shēng zhèng nòng diū le qǐng bāng wǒ bǔ fā",
    "窓口で、なくしたものを先に伝えてから再発行を頼みます。",
    ["Please fill out this form.", "请填一下这张表。", "請填一下這張表。", "この用紙に記入してください。"]);
  prepare("説明が速すぎて、最後のところが聞き取れませんでした。", "That was a little too fast for me. I missed the last part.",
    "讲解得太快了，最后的部分我没听清楚。", "講解得太快了，最後的部分我沒聽清楚。",
    "jiǎng jiě de tài kuài le zuì hòu de bù fen wǒ méi tīng qīng chu",
    "全部ではなく最後の部分を聞き直したいときに使えます。", repeat);
  prepare("充電できる席に移ってもいいですか？", "Could I move to a seat where I can charge my device?",
    "我可以换到能充电的座位吗？", "我可以換到能充電的座位嗎？", "wǒ kě yǐ huàn dào néng chōng diàn de zuò wèi ma",
    "カフェなどで、移動する前にお店の人に尋ねます。",
    ["The seats by the window have outlets.", "靠窗的座位有插座。", "靠窗的座位有插座。", "窓際の席にはコンセントがあります。"]);
  prepare("一緒に頼んだスープがまだ来ていません。", "The soup we ordered with this hasn't arrived yet.",
    "一起点的汤还没来。", "一起點的湯還沒來。", "yì qǐ diǎn de tāng hái méi lái",
    "追加注文ではなく、先に頼んだ料理について確認したいときに使います。", check);
  prepare("お箸をもう一膳いただけますか？", "Could I have another pair of chopsticks?",
    "可以再给我一双筷子吗？", "可以再給我一雙筷子嗎？", "kě yǐ zài gěi wǒ yì shuāng kuài zi ma",
    "箸は二本で一膳です。追加で一組お願いするときの言い方です。",
    ["Of course. I'll bring them over.", "好的，我这就拿来。", "好的，我這就拿來。", "はい、すぐお持ちします。"]);
  for (const [prefix, when, simplified, traditional] of [
    ["今日", "today", "今天", "今天"], ["今回", "this time", "这次", "這次"], ["今夜", "tonight", "今晚", "今晚"]
  ]) {
    add(expand("します|しておきます|させていただきます", [prefix + "は遠慮～", prefix + "は遠慮～ね"]),
      "I'll pass " + when + ", thanks.", simplified + "我就不了，谢谢。", traditional + "我就不了，謝謝。",
      "誘いや申し出をやわらかく断るときの言い方です。",
      ["OK, maybe next time.", "好，那下次吧。", "好，那下次吧。", "わかりました。また今度ね。"]);
  }
  prepare("この荷物は夕方まで預かってもらえますか？", "Could you keep this luggage until this evening?",
    "可以帮我保管这件行李到傍晚吗？", "可以幫我保管這件行李到傍晚嗎？", "kě yǐ bāng wǒ bǎo guǎn zhè jiàn xíng li dào bàng wǎn ma",
    "ホテルなどで荷物を預ける際、引き取りの時間も一緒に伝えます。", allow);
  prepare("朝食を持ち帰り用に包んでもらえますか？", "Could you pack my breakfast to go?",
    "可以帮我把早餐打包带走吗？", "可以幫我把早餐打包帶走嗎？", "kě yǐ bāng wǒ bǎ zǎo cān dǎ bāo dài zǒu ma",
    "その場で食べず、持ち帰りたいときに使います。", allow);
  prepare("この用紙の裏にも住所を書きますか？", "Should I write my address on the back of this form too?",
    "这张表格的背面也要写地址吗？", "這張表格的背面也要寫地址嗎？", "zhè zhāng biǎo gé de bèi miàn yě yào xiě dì zhǐ ma",
    "表にも記入した項目を裏面にも書く必要があるか確認します。",
    ["No, just on the front.", "不用，只写正面就行。", "不用，只寫正面就行。", "いいえ、表だけで大丈夫です。"]);

  function examples(language) {
    const index = languages.indexOf(language);
    return JSON.stringify(index < 0 ? [] : phrases.map(group => group[index]));
  }

  add("おはよう|おはようございます", "Good morning|Morning", "早上好|早安|早", "早上好|早安|早",
    "朝に会ったときの挨拶です。相手から先に言われたら、同じ挨拶を返せます。",
    ["Good morning!", "早上好！", "早安！", "おはようございます！"]);
  add("こんにちは|どうもこんにちは", "Hello|Hi|Good afternoon", "你好|您好|你们好|下午好", "你好|您好|你們好|下午好",
    "顔を合わせたときの挨拶です。お店で用件を切り出す前のひと言にも使えます。",
    ["Hello!", "你好！", "你好！", "こんにちは！"]);
  add("こんばんは", "Good evening", "晚上好", "晚上好",
    "夜、会ったときの挨拶です。寝る前に別れるときの挨拶とは使い分けます。",
    ["Good evening!", "晚上好！", "晚上好！", "こんばんは！"]);
  add("はじめまして|初めまして|お会いできてうれしいです|お会いできて嬉しいです",
    "Nice to meet you|It's nice to meet you|Pleased to meet you", "很高兴认识你|很高兴认识您|认识你很高兴", "很高興認識你|很高興認識您|認識你很高興",
    "初対面で、会えてうれしいと伝える挨拶です。自己紹介の前後に添えられます。",
    ["Nice to meet you too.", "我也很高兴认识你。", "我也很高興認識你。", "こちらこそ、お会いできてうれしいです。"]);
  add("元気ですか？|お元気ですか？|元気？", "How are you?|How are you doing?", "你好吗？|您好吗？|你最近好吗？", "你好嗎？|您好嗎？|你最近好嗎？",
    "相手の調子を尋ねます。短く答えた後で、相手にも聞き返すと会話が続きます。",
    ["I'm good, thanks. How about you?", "我很好，谢谢。你呢？", "我很好，謝謝。你呢？", "元気です、ありがとう。あなたは？"]);
  add("ありがとう|ありがとうございます|どうもありがとう|どうもありがとうございます|ありがとうございました",
    "Thanks|Thank you|Thank you very much|Thanks a lot|Thanks so much", "谢谢|谢谢你|谢谢您|非常感谢|多谢", "謝謝|謝謝你|謝謝您|非常感謝|多謝",
    "何かをしてもらった直後にお礼を伝えます。何が助かったかを続けると、より具体的に伝わります。",
    ["You're welcome.", "不客气。", "不客氣。", "どういたしまして。"]);
  add("また明日|また明日ね|また明日会いましょう", "See you tomorrow|See you tomorrow then", "明天见|明天再见", "明天見|明天再見",
    "明日も会う相手と別れるときの挨拶です。これだけで待ち合わせ時刻を決めるわけではありません。",
    ["See you tomorrow!", "明天见！", "明天見！", "また明日！"]);
  add("おやすみ|おやすみなさい", "Good night|Goodnight", "晚安", "晚安",
    "寝る前など、夜に別れるときの挨拶です。会ったばかりの相手への挨拶とは異なります。",
    ["Good night. Sleep well!", "晚安，睡个好觉！", "晚安，睡個好覺！", "おやすみなさい。ぐっすり寝てね！"]);
  add("ごめん|ごめんなさい", "I'm sorry|I am sorry|Sorry|I'm very sorry", "对不起|很抱歉|抱歉", "對不起|很抱歉|抱歉",
    "自分のしたことを謝るひと言です。何について謝るかは、必要に応じて別に伝えます。",
    ["That's okay.", "没关系。", "沒關係。", "大丈夫ですよ。"]);
  add("すみません", "Excuse me", "请问", "請問",
    "この訳では謝罪と決めず、相手に声をかけてから質問を続ける形として読めます。");

  add("申し訳ありません|申し訳ございません|大変申し訳ありません",
    "I'm sorry|I am sorry|I'm very sorry|I am very sorry|I sincerely apologize", "很抱歉|非常抱歉|实在对不起|对不起", "很抱歉|非常抱歉|實在對不起|對不起",
    "改まったお詫びです。何を謝っているかを添えると伝わりやすくなります。日本語と訳文で丁寧さの度合いは同じとは限りません。",
    ["Thank you for apologizing.", "谢谢你的道歉。", "謝謝你的道歉。", "謝ってくださってありがとうございます。"]);
  add("さようなら|さよなら", "Goodbye|Bye|Bye-bye", "再见|拜拜", "再見|拜拜",
    "別れ際の挨拶です。次にいつ会うかは指定していません。",
    ["Goodbye!", "再见！", "再見！", "さようなら！"]);
  add("久しぶり|久しぶりです|お久しぶりです", "Long time no see|It's been a while|It's been a long time",
    "好久不见|好久不见了", "好久不見|好久不見了",
    "以前会ったことのある相手と、しばらくぶりに会ったときに使います。初対面の挨拶ではありません。",
    ["How have you been?", "最近怎么样？", "最近怎麼樣？", "最近どうしていましたか？"]);
  add("私は留学生です|留学生です", "I'm an international student|I am an international student|I'm a foreign student",
    "我是留学生|我是一名留学生", "我是留學生|我是一名留學生",
    "自己紹介で留学生という立場を伝えます。出身地や滞在期間は別に伝える情報です。",
    ["What are you studying?", "你在学什么？", "你在學什麼？", "何を勉強していますか？"]);
  for (const [subject, english, simplified, traditional] of [
    ["英語", "English", "英语|英文", "英語|英文"], ["中国語", "Chinese", "中文|汉语", "中文|漢語"]
  ]) {
    add(expand(subject, ["～を勉強しています", "～を勉強中です", "～を勉強してます", "私は～を勉強しています"]),
      expand(english, ["I'm learning ～", "I am learning ～", "I'm studying ～", "I am studying ～"]),
      expand(simplified, ["我在学～", "我正在学习～", "我在学习～"]), expand(traditional, ["我在學～", "我正在學習～", "我在學習～"]),
      "今取り組んでいる言語を自己紹介で伝えます。会話力の程度までは示しません。",
      ["How long have you been learning it?", "你学了多久了？", "你學了多久了？", "どのくらい勉強していますか？"]);
  }

  for (const [action, english, simplified, traditional, context, reply] of [
    ["ここに座って", "sit here", "坐在这里|坐这里|坐在这儿|坐这儿", "坐在這裡|坐這裡|坐在這兒|坐這兒",
      "座る前に、その場所を使ってよいか尋ねます。", ["Sure, have a seat.", "可以，请坐。", "可以，請坐。", "どうぞ、お座りください。"]],
    ["この席に座って", "sit in this seat|take this seat|sit here", "坐这个座位|坐在这个座位上|坐这里", "坐這個座位|坐在這個座位上|坐這裡",
      "席を指して、使ってよいか確認します。", ["Of course. Have a seat.", "当然，请坐。", "當然，請坐。", "もちろんです。お座りください。"]],
    ["窓を開けて", "open the window", "开窗|打开窗户|把窗户打开", "開窗|打開窗戶|把窗戶打開",
      "自分で窓を開ける前に、周りの人に確認します。"],
    ["写真を撮って", "take a picture|take a photo", "拍照|拍张照片", "拍照|拍張照片",
      "撮影する前の確認です。誰かに写真を撮ってもらう依頼とは別です。"],
    ["ここで写真を撮って", "take a photo here|take a picture here|take pictures here|take photos here", "在这里拍照|在这儿拍照", "在這裡拍照|在這兒拍照",
      "この場所で撮影する前に確認します。人物を撮るときは本人の希望も確認しましょう。"],
    ["ペンを借りて|ペンをお借りして", "borrow a pen|borrow your pen", "借一支笔|借支笔|借用你的笔", "借一支筆|借支筆|借用你的筆",
      "あとで返す前提でペンを借りたいときに使います。", ["Sure, here you go.", "好，给你。", "好，給你。", "いいですよ、どうぞ。"]],
    ["この本を借りて", "borrow this book|check out this book", "借这本书", "借這本書", "借りたい本を示して尋ねます。貸出期間は別に確認します。"],
    ["トイレに行って|お手洗いに行って", "go to the bathroom|go to the restroom|use the restroom|go to the toilet", "去洗手间|去厕所|去上厕所", "去洗手間|去廁所|去上廁所",
      "授業中などに、お手洗いに行く許可を求めます。場所を尋ねる表現ではありません。"],
    ["質問して|質問をして", "ask a question|ask you a question", "提问|问个问题|问一个问题", "提問|問個問題|問一個問題",
      "話の切れ目で、質問を切り出す前に使います。", ["Of course. What's your question?", "当然，你想问什么？", "當然，你想問什麼？", "もちろん。何を聞きたいですか？"]],
    ["一緒に行って", "come with you|go with you", "跟你一起去|和你一起去", "跟你一起去|和你一起去",
      "相手の予定に自分も加われるかを尋ねます。こちらから相手を誘うのとは向きが逆です。"],
    ["ここで待って", "wait here", "在这里等|在这儿等", "在這裡等|在這兒等", "自分がこの場所で待ってよいか確認します。"],
    ["明日提出して|明日出して", "submit it tomorrow|hand it in tomorrow|turn it in tomorrow", "明天交|明天提交", "明天交|明天提交",
      "提出日を明日にしてよいか相談します。すでに期限が延びたという意味ではありません。", check]
  ]) {
    const permission = ["我可以～吗？", "可以～吗？", "我能～吗？", "我～可以吗？"];
    const permissionTraditional = ["我可以～嗎？", "可以～嗎？", "我能～嗎？", "我～可以嗎？"];
    add(expand(action, ["～もいいですか？", "～いいですか？", "～もよろしいですか？", "～も大丈夫ですか？", "～もいい？", "～いい？"]),
      expand(english, ["Can I ～?", "May I ～?", "Could I ～?", "Is it okay if I ～?", "Is it OK if I ～?"]),
      expand(simplified, permission), expand(traditional, permissionTraditional),
      [context + "行動するのは I（自分）です。", context + "文末の「吗」で相手の意向を尋ねます。", context + "文末の「嗎」で相手の意向を尋ねます。"], reply || allow);
  }

  add("この席は空いていますか？|この席、空いていますか？|この席、空いてますか？|この席空いてますか？|ここ空いてますか？|この席は空いてますか？",
    "Is this seat available?|Is this seat free?|Is this seat open?|Is this seat taken?", "这个座位空着吗？|这个座位有人吗？|这里有人坐吗？", "這個座位空著嗎？|這個座位有人嗎？|這裡有人坐嗎？",
    "座る前に席の空きを確認します。「空いているか」と「人がいるか」では、はい・いいえの向きが逆です。席を使えるかまで聞き取りましょう。",
    ["Go ahead, it's free.", "没人坐，请坐。", "沒人坐，請坐。", "空いていますよ、どうぞ。"]);
  add("部活の見学だけでもいいですか？|部活を見学するだけでもいいですか？",
    "Would it be okay if I just watched a club session?|Can I just watch a club session?|Can I just observe the club activities?",
    "我可以只旁观社团活动吗？|只参观社团活动可以吗？|我可以只参观社团活动吗？",
    "我可以只旁觀社團活動嗎？|只參觀社團活動可以嗎？|我可以只參觀社團活動嗎？",
    ["入部や参加を決める前に、just で希望を「見るだけ」に絞ります。", "「只」を動作の前に置き、参加せず見学だけでもよいか確認します。", "「只」を動作の前に置き、参加せず見学だけでもよいか確認します。"],
    ["Sure, you can just watch.", "可以，只看也行。", "可以，只看也行。", "いいですよ、見るだけでも大丈夫です。"]);
  add("部活の見学だけでもいいですか？", "Can I just visit the club activities?", "", "",
    "Can I で許可を尋ね、just で範囲を絞っています。見ているだけなら、visit より watch のほうが明確です。");

  for (const [action, english, simplified, traditional, usage, reply] of [
    ["もう一度言って|もう一回言って", "say that again|say it again|repeat that|repeat it|repeat what you said",
      "再说一遍|再说一次|再讲一遍", "再說一遍|再說一次|再講一遍",
      ["聞き取れなかった直後に使います。again や repeat で、説明ではなく繰り返しを頼みます。", "「再」はもう一度、「一遍」「一次」は繰り返す回数です。", "「再」はもう一度、「一遍」「一次」は繰り返す回数です。"], repeat],
    ["もう少しゆっくり話して|もうちょっとゆっくり話して|もう少しゆっくりしゃべって", "speak a little more slowly|speak a bit more slowly|speak a little slower|talk a little slower|speak more slowly|speak slower",
      "说慢一点|说得慢一点|说得慢点|说慢点|说得再慢一点|再说慢一点|再说慢点", "說慢一點|說得慢一點|說得慢點|說慢點|說得再慢一點|再說慢一點|再說慢點",
      "相手の話す速さを少し落としてほしいときの依頼です。すでに話した部分の繰り返しとは別です。", slow],
    ["ゆっくり話して|ゆっくりしゃべって", "speak slowly|talk slowly", "慢慢说|说慢点|说慢一点", "慢慢說|說慢點|說慢一點",
      "話の内容ではなく、話す速さについてのお願いです。", slow],
    ["もう一度ゆっくり言って|もう一度ゆっくり話して|ゆっくりもう一度言って", "say that again slowly|say it again slowly|repeat that slowly|repeat it slowly|say that again more slowly",
      "慢慢地再说一遍|再慢慢说一遍|慢一点再说一遍", "慢慢地再說一遍|再慢慢說一遍|慢一點再說一遍",
      "繰り返すことと、ゆっくり言うことの両方を頼みます。",
      ["Sure, I'll repeat it slowly.", "好，我慢慢地再说一遍。", "好，我慢慢地再說一遍。", "はい、ゆっくりもう一度言いますね。"]],
    ["ここに書いて", "write it here|write that here|write it down here", "写在这里|写在这儿", "寫在這裡|寫在這兒",
      "聞き取りが難しいときなどに、書いてほしい場所を指して頼みます。", ["Right here?", "写在这里吗？", "寫在這裡嗎？", "ここにですか？"]],
    ["手伝って", "help me|give me a hand", "帮帮我|帮我一下|帮个忙", "幫幫我|幫我一下|幫個忙",
      "手を借りたいときの切り出しです。何を手伝ってほしいかは、この後に伝えます。",
      ["What do you need help with?", "你需要我帮什么忙？", "你需要我幫什麼忙？", "何を手伝えばいいですか？"]],
    ["写真を撮って", "take a picture for me|take a photo for me", "帮我拍张照|帮我拍照", "幫我拍張照|幫我拍照",
      "相手に撮影を頼みます。自分が撮影してよいかを尋ねる表現とは違います。", ["Sure. Where should I stand?", "好，我站在哪里？", "好，我站在哪裡？", "いいですよ。どこに立てばいいですか？"]]
  ]) {
    add(expand(action, ["～ください", "～くださいませんか？", "～もらえますか？", "～もらえませんか？", "～くれますか？",
      "～くれませんか？", "～いただけますか？", "～いただけませんか？", "～もらってもいいですか？", "～もらえる？", "～くれる？"]),
      expand(english, ["Could you ～?", "Could you please ～?", "Could you ～, please?", "Can you ～?", "Can you please ～?", "Please ～", "～, please"]),
      expand(simplified, ["请～", "请你～", "能～吗？", "你能～吗？", "可以～吗？", "你可以～吗？", "能不能～？", "麻烦你～"]),
      expand(traditional, ["請～", "請你～", "能～嗎？", "你能～嗎？", "可以～嗎？", "你可以～嗎？", "能不能～？", "麻煩你～"]),
      usage, reply);
  }

  add("もう一度お願いします|もう一回お願いします", "One more time, please|Once again, please|Could you repeat that?|Could you say that again?",
    "请再说一遍|请再说一次|能再说一遍吗？", "請再說一遍|請再說一次|能再說一遍嗎？",
    "この訳では、直前の言葉を聞き返すときに使えます。相手が話し終えたところで頼みます。", repeat);
  add("最後のところだけ、もう少しゆっくり言ってもらえますか？|最後のところだけもう少しゆっくり言ってもらえますか？",
    "Could you repeat just the last part a little more slowly?|Could you say just the last part a little more slowly?",
    "可以只把最后那部分再说一遍，说得稍微慢一点吗？|只有最后部分，可以再慢一点说吗？",
    "可以只把最後那部分再說一遍，說得稍微慢一點嗎？|只有最後部分，可以再慢一點說嗎？",
    "聞き取れなかった範囲を最後の部分だけに絞り、話す速さも指定します。",
    ["Sure, just the last part.", "好，只说最后那部分。", "好，只說最後那部分。", "はい、最後のところだけですね。"]);
  add("最後のところだけ、もう少しゆっくり言ってもらえますか？", "Could you say the last part a little more slowly?", "", "",
    "Could you で相手に頼み、a little more slowly で速さを指定します。「だけ」を強調するなら the last part の前に just を置きます。");
  add("これはどういう意味ですか？|これはどういう意味ですかね？|これはどんな意味ですか？",
    "What does this mean?|What's the meaning of this?", "这是什么意思？|这个是什么意思？", "這是什麼意思？|這個是什麼意思？",
    "わからない部分を指して、意味を尋ねます。発音を聞きたいときとは使い分けます。",
    ["Which part?", "哪一部分？", "哪一部分？", "どの部分ですか？"]);
  add("この単語はどういう意味ですか？|この単語の意味は何ですか？",
    "What does this word mean?|What's the meaning of this word?", "这个单词是什么意思？|这个词是什么意思？", "這個單字是什麼意思？|這個詞是什麼意思？",
    "知りたい単語を指し示して、意味を尋ねます。使われた文も見せると語義を絞れます。",
    ["Can you show me the sentence?", "能给我看看原句吗？", "能給我看看原句嗎？", "その文を見せてもらえますか？"]);
  add("寮の門限は平日も週末も同じですか？|寮の門限は平日と週末で同じですか？",
    "Is the dorm curfew the same on weekdays and weekends?|Is the curfew in the dormitory the same on weekdays and weekends?",
    "宿舍平日和周末的门禁时间一样吗？|宿舍的宵禁平日和周末都一样吗？", "宿舍平日和週末的門禁時間一樣嗎？|宿舍的宵禁平日和週末都一樣嗎？",
    "平日と週末のルールが同じかを比べます。実際の門限が何時かは、別に確認します。",
    ["Let's check the dorm rules.", "我们看看宿舍规定吧。", "我們看看宿舍規定吧。", "寮の規則を一緒に確認しましょう。"]);
  add("レポートは金曜日までですか、それとも金曜日に出すんですか？|レポートは金曜日までですか？それとも金曜日に出すんですか？",
    "Is the report due by Friday, or do we have to hand it in on Friday?|Is the report due by Friday or on Friday?",
    "报告是最迟周五交，还是必须周五当天交？", "報告是最遲週五交，還是必須週五當天交？",
    ["by Friday は金曜を期限とする言い方、on Friday は金曜当日の指定です。or でどちらかを確認します。",
      "「最迟」は期限、「当天」は当日の指定です。「还是」で二つの条件を並べて尋ねます。",
      "「最遲」は期限、「當天」は当日の指定です。「還是」で二つの条件を並べて尋ねます。"],
    ["Let me check the instructions.", "我看一下要求。", "我看一下要求。", "指示を確認しますね。"]);
  add("レポートは金曜日までですか、それとも金曜日に出すんですか？", "Is the report by Friday or on Friday?", "报告是周五之前，还是周五提交？", "報告是週五之前，還是週五提交？",
    ["by は期限、on は当日を示します。report の後に due があると、提出期限の話だと明確になります。",
      "「还是」で二択を示します。「周五之前」だけでは金曜当日を含むかあいまいなので、当日でもよいか確認しましょう。",
      "「還是」で二択を示します。「週五之前」だけでは金曜当日を含むかあいまいなので、当日でもよいか確認しましょう。"]);
  add("宿題はいつまでですか？|宿題の締め切りはいつですか？|宿題の提出期限はいつですか？",
    "When is the homework due?|When is the homework deadline?|When do we have to turn in the homework?",
    "作业什么时候交？|作业什么时候截止？|作业的截止日期是什么时候？", "作業什麼時候交？|作業什麼時候截止？|作業的截止日期是什麼時候？",
    "宿題の提出期限を確認します。日付だけでなく時刻も必要なら、何時までか聞き足します。", check);
  add("私はもう提出しましたが、友達はまだです。|私はもう提出しましたが友達はまだです",
    "I've already submitted it, but my friend hasn't.|I have already submitted it, but my friend hasn't.",
    "我已经提交了，但是朋友还没有。|我已经交了，但我朋友还没交。", "我已經提交了，但是朋友還沒有。|我已經交了，但我朋友還沒交。",
    ["後半の hasn't は hasn't submitted it の省略です。自分は提出済み、友達は未提出という対比です。",
      "自分の「已经」と友達の「还没」で、提出済みと未提出を対比します。", "自分の「已經」と友達の「還沒」で、提出済みと未提出を対比します。"],
    ["When is it due?", "什么时候截止？", "什麼時候截止？", "提出期限はいつですか？"]);
  add("締め切りを二日だけ延ばしていただけませんか？|締め切りを2日だけ延ばしていただけませんか？",
    "Could you extend the deadline by just two days?|Could you extend the deadline by only two days?",
    "可以只把截止日期延长两天吗？", "可以只把截止日期延長兩天嗎？",
    "延長を丁寧に頼む形です。「二日だけ」は新しい日付ではなく、希望する延長幅です。", check);
  add("締め切りを二日だけ延ばしていただけませんか？|締め切りを2日だけ延ばしていただけませんか？",
    "Could you extend the deadline by two days?", "可以把截止日期延长两天吗？", "可以把截止日期延長兩天嗎？",
    ["by two days は延長幅です。「だけ」を明示するなら by の後に just を添えます。",
      "「延长两天」は二日延ばすことです。「だけ」という限定までは明示されていません。",
      "「延長兩天」は二日延ばすことです。「だけ」という限定までは明示されていません。"]);
  add("金曜までではなく、金曜の午後に提出してください。|金曜日までではなく、金曜日の午後に提出してください。",
    "Please submit it on Friday afternoon, not by Friday.", "", "",
    "on Friday afternoon で提出する時間帯を指定し、not by Friday で「金曜までならいつでも」という読み方を打ち消します。",
    ["Got it. Friday afternoon.", "明白了，周五下午。", "明白了，週五下午。", "わかりました。金曜の午後ですね。"]);

  for (const [action, english, simplified, traditional] of [
    ["一緒にお昼を食べ|一緒にお昼ご飯を食べ|一緒に昼食を食べ|一緒にランチを食べ|一緒にランチし|一緒に昼食をとり|お昼ご飯を一緒に食べ",
      "have lunch together|eat lunch together|grab lunch together", "一起吃午饭|一起吃午餐", "一起吃午飯|一起吃午餐"],
    ["一緒にご飯を食べ|一緒に食事をし", "eat together|have a meal together", "一起吃饭", "一起吃飯"],
    ["一緒にご飯を食べに行き|一緒に食事に行き", "go out to eat together|go get something to eat together", "一起去吃饭", "一起去吃飯"],
    ["一緒に勉強し", "study together", "一起学习", "一起學習"],
    ["放課後に一緒に勉強し|放課後一緒に勉強し", "study together after school", "放学后一起学习", "放學後一起學習"],
    ["一緒に行き", "go together", "一起去", "一起去"],
    ["一緒に帰り", "go home together|head back together", "一起回去|一起回家", "一起回去|一起回家"]
  ]) {
    add(expand(action, ["～ませんか？", "～ましょうか？"]),
      expand(english, ["Would you like to ～?", "Do you want to ～?", "Shall we ～?", "Why don't we ～?"]),
      expand(simplified, ["要不要～？", "我们～好吗？", "我们～怎么样？", "要～吗？", "你想～吗？", "～吗？"]),
      expand(traditional, ["要不要～？", "我們～好嗎？", "我們～怎麼樣？", "要～嗎？", "你想～嗎？", "～嗎？"]),
      "「一緒に」と相手を誘い、都合を尋ねます。提案の段階で、相手が参加を決めたわけではありません。", accept);
  }
  add("一緒にお昼を食べませんか？|一緒にお昼ご飯を食べませんか？|一緒にランチしませんか？|一緒に昼食をとりませんか？",
    "Would you like to have lunch with me?|Would you like to join me for lunch?|Do you want to have lunch with me?",
    "要不要和我一起吃午饭？|你愿意和我一起吃午饭吗？", "要不要和我一起吃午飯？|你願意和我一起吃午飯嗎？",
    "相手に一緒に昼食を取らないかと誘いかけます。時間や場所は返事を聞いてから相談できます。", accept);
  add("一緒にお昼食べない？|一緒にお昼を食べない？|お昼一緒に食べない？|お昼、一緒に食べない？",
    "Want to have lunch together?|Do you want to have lunch together?|Want to grab lunch?|Would you like to have lunch together?",
    "要不要一起吃午饭？|一起吃午饭吗？|一起吃午餐吗？", "要不要一起吃午飯？|一起吃午飯嗎？|一起吃午餐嗎？",
    "親しい相手を昼食に誘う言い方です。ここでの「食べない？」は、自分が食べないという宣言ではありません。", accept);
  add("一緒に行かない？|一緒に行きませんか？", "Want to come with me?|Would you like to come with me?|Do you want to come with me?",
    "要不要跟我一起去？|你想和我一起去吗？", "要不要跟我一起去？|你想和我一起去嗎？",
    "自分が行くところに相手を誘います。相手に同行の許可を求めるのとは向きが逆です。", accept);
  const nextTime = ["No worries. Maybe next time!", "没关系，下次吧！", "沒關係，下次吧！", "気にしないで。また今度！"];
  const decline = "誘いにお礼を言ってから、今回は参加しないと伝えます。今後も断るという意味には限りません。";
  const thanks = "誘ってくれてありがとう|お誘いありがとうございます|お誘いありがとう|ご招待ありがとうございます";
  const pass = "今回は遠慮します|今回は遠慮しておきます|今回は参加を見送ります|今回は辞退します|今回はやめておきます";
  const thanksPrefixes = expand(thanks, ["～。", "～。でも", "～、でも", "～、", "～"]);
  const declines = thanksPrefixes.split("|").flatMap(prefix => pass.split("|").map(ending => prefix + ending)).join("|");
  add(declines,
    "Thanks for inviting me, but I'll pass this time.|Thank you for inviting me, but I'll pass this time.|Thanks for the invitation, but I'll pass this time.|Thank you for the invitation. I will not participate this time.|Thanks for inviting me. I'll pass this time.|Thank you for the invitation, but I'll pass this time.",
    "谢谢你邀请我，不过这次我就不去了。|谢谢你的邀请。 这次不参加。|谢谢你的邀请，这次我就不去了。|谢谢你邀请我，但这次我就不去了。",
    "謝謝你邀請我，不過這次我就不去了。|謝謝你的邀請。這次不參加。|謝謝你的邀請，這次我就不去了。|謝謝你邀請我，但這次我就不去了。",
    decline, nextTime);
  add(pass, "I'll pass this time|I will pass this time|I won't join this time|I'll sit this one out",
    "这次我就不去了|这次我就不参加了|我这次不参加|这次不参加了", "這次我就不去了|這次我就不參加了|我這次不參加|這次不參加了",
    "今回の誘いを断るときに使えます。相手に行動を控えるよう頼む表現とは異なります。", nextTime);
  add(declines, "Thank you for inviting me. But I'll refrain this time.", "", "",
    "お礼の後の but で話を切り替えます。refrain は何を控えるかがあいまいで、誘いを断るなら I'll pass this time が自然です。");
  add(expand(thanks, ["～。今回は返事を保留します", "～、今回は返事を保留します"]),
    "Thanks for inviting me. I'll get back to you about this.|Thank you for the invitation. I'll hold off on answering for now.",
    "谢谢你的邀请。这次暂缓回复。|谢谢你的邀请，我晚点再答复。", "謝謝你的邀請。這次暫緩回覆。|謝謝你的邀請，我晚點再答覆。",
    "今は返事をしないという保留です。参加するとも断るとも伝えていません。",
    ["When can you let me know?", "你什么时候能告诉我？", "你什麼時候能告訴我？", "いつ返事をもらえますか？"]);
  add("お誘いありがとうございます。今回は返事を保留します。", "Thank you for the invitation. I will hold back the reply this time.", "", "",
    "reply は参加そのものではなく返事を指します。保留を伝えるなら、hold back より hold off on answering のほうが自然です。");
  add("今回は行けません|今回は行けない|今回は参加できません", "I can't make it this time|I can't go this time|I can't join this time|I can't attend this time",
    "我这次去不了|这次我去不了|这次我不能去|我这次不能参加", "我這次去不了|這次我去不了|這次我不能去|我這次不能參加",
    "今回の都合がつかないことを伝えます。行きたくないと理由まで言っているわけではありません。", nextTime);
  add("今日は行けません|今日は行けない", "I can't go today|I can't make it today", "我今天去不了|今天我去不了|今天不能去|我今天不能去", "我今天去不了|今天我去不了|今天不能去|我今天不能去",
    "今日に限って行けないことを伝えます。別の日にも行けないという意味ではありません。", nextTime);
  add("誘ってくれてありがとう。今回は行けないので、また誘ってね。|誘ってくれてありがとう。今回は行けないのでまた誘ってね。",
    "Thank you for inviting me. I can't go this time, so please invite me again.|Thanks for inviting me. I can't make it this time, but please invite me again.",
    "谢谢你邀请我。这次去不了，下次再邀请我吧。", "謝謝你邀請我。這次去不了，下次再邀請我吧。",
    "今回は行けないと断った後に、次も誘ってほしいと添えます。次回の参加を確約する表現ではありません。",
    ["Of course, I'll ask you again.", "当然，下次再约你。", "當然，下次再約你。", "もちろん、また誘いますね。"]);
  add("誘ってくれてありがとう。今回は行けるけど、次は行けないよ。",
    "Thank you for inviting me. I can go this time, but I can't go next time.",
    "谢谢你邀请我。这次可以去，但是下次去不了了。", "謝謝你邀請我。這次可以去，但是下次去不了了。",
    "今回と次回で都合が違うことを伝えます。行けないのは後半の「次」のほうです。",
    ["Great, see you this time!", "好，那这次见！", "好，那這次見！", "では、今回は会えますね！"]);
  add("今日の食事の話は、今はしないでおきます。|今日の食事の話は今はしないでおきます。",
    "I won't talk about today's meal now.", "今天吃饭的事，现在就不说了。", "今天吃飯的事，現在就不說了。",
    ["won't の後ろは talk です。今は話さないという意味で、食事を断ったとは限りません。",
      "「现在」と「不说」が結び付き、今は話さないという意味です。食事自体の辞退とは別です。",
      "「現在」と「不說」が結び付き、今は話さないという意味です。食事自体の辞退とは別です。"]);

  for (const [place, english, simplified, traditional] of [
    ["トイレ|お手洗い", "restroom|bathroom|toilet|washroom", "洗手间|厕所|卫生间", "洗手間|廁所|衛生間"],
    ["駅", "station|train station", "车站|火车站", "車站|火車站"],
    ["バス停|バス乗り場", "bus stop", "公交车站|公交站|巴士站|公共汽车站", "公車站|巴士站|公共汽車站"],
    ["教室", "classroom", "教室", "教室"],
    ["図書館", "library", "图书馆", "圖書館"],
    ["寮|学生寮", "dorm|dormitory", "宿舍|学生宿舍", "宿舍|學生宿舍"],
    ["食堂|学食", "cafeteria|dining hall", "食堂|餐厅", "食堂|餐廳"],
    ["体育館", "gym|gymnasium", "体育馆", "體育館"],
    ["出口", "exit", "出口", "出口"],
    ["受付", "reception desk|front desk", "前台|接待处", "櫃檯|接待處"]
  ]) {
    add(expand(place, ["～はどこですか？", "～はどこにありますか？", "～はどこでしょうか？", "～はどこ？", "～どこですか？"]),
      expand(english, ["Where is the ～?", "Where's the ～?", "Where is the ～ located?"]),
      expand(simplified, ["～在哪里？", "～在哪儿？", "～在哪？", "请问～在哪里？", "请问，～在哪里？"]),
      expand(traditional, ["～在哪裡？", "～在哪兒？", "～在哪？", "請問～在哪裡？", "請問，～在哪裡？"]),
      ["Where で場所を尋ねます。経路ではなく場所を知りたいときの聞き方です。",
        "場所の名前の後に「在哪…」を置き、どこにあるか尋ねます。", "場所の名前の後に「在哪…」を置き、どこにあるか尋ねます。"],
      ["I'll show you.", "我带你去。", "我帶你去。", "案内しますね。"]);
    add(expand(place, ["～にはどう行けばいいですか？", "～へはどう行けばいいですか？", "～までどう行けばいいですか？", "～にはどうやって行けばいいですか？", "～までどうやって行けばいいですか？"]),
      expand(english, ["How do I get to the ～?", "How can I get to the ～?"]),
      expand(simplified, ["去～怎么走？", "怎么去～？", "到～怎么走？", "～怎么走？"]),
      expand(traditional, ["去～怎麼走？", "怎麼去～？", "到～怎麼走？", "～怎麼走？"]),
      ["How で行き方を尋ね、get to の後に目的地を置いています。", "「怎么」で方法を尋ねます。場所の名前と組み合わせると行き方を聞けます。", "「怎麼」で方法を尋ねます。場所の名前と組み合わせると行き方を聞けます。"],
      ["I can show you on the map.", "我可以在地图上指给你看。", "我可以在地圖上指給你看。", "地図でお見せできますよ。"]);
  }

  for (const [place, english, simplified, traditional] of [
    ["学校", "school", "学校", "學校"], ["図書館", "the library", "图书馆", "圖書館"],
    ["駅", "the station|the train station", "车站|火车站", "車站|火車站"], ["空港", "the airport", "机场", "機場"],
    ["スーパー", "the supermarket", "超市", "超市"], ["博物館", "the museum", "博物馆", "博物館"],
    ["郵便局", "the post office", "邮局", "郵局"], ["寮", "the dorm|the dormitory", "宿舍", "宿舍"],
    ["公園", "the park", "公园", "公園"], ["食堂", "the cafeteria", "食堂", "食堂"]
  ]) {
    add(expand(place, ["～に行きたいです", "～へ行きたいです", "～に行きたい"]),
      expand(english, ["I want to go to ～", "I'd like to go to ～", "I would like to go to ～"]),
      expand(simplified, ["我想去～"]), expand(traditional, ["我想去～"]),
      ["go to の後ろが目的地です。そこへ行きたいという希望で、決まった予定とは限りません。",
        "「想」の後ろに動作、「去」の後ろに目的地を置いて希望を伝えます。", "「想」の後ろに動作、「去」の後ろに目的地を置いて希望を伝えます。"]);
    add(expand(place, ["～に行きたくないです", "～に行きたくありません", "～には行きたくないです", "～に行きたくない"]),
      expand(english, ["I don't want to go to ～", "I do not want to go to ～"]), expand(simplified, ["我不想去～"]), expand(traditional, ["我不想去～"]),
      ["want の前で否定し「行きたくない」と伝えます。行けないという事情は示していません。",
        "「不想」で希望を否定します。「不能」とは違い、行けない事情があるとは限りません。", "「不想」で希望を否定します。「不能」とは違い、行けない事情があるとは限りません。"]);
    add(expand(place, ["～に行く予定です", "～へ行く予定です", "～に行くつもりです"]),
      expand(english, ["I plan to go to ～", "I'm planning to go to ～"]), expand(simplified, ["我打算去～", "我计划去～"]), expand(traditional, ["我打算去～", "我計劃去～"]),
      "これからの予定を示す言葉の後に、行くという動作と目的地を置いています。すでに行ったという報告ではありません。");
    add(expand(place, ["～に行ったことがあります", "～へ行ったことがあります"]),
      expand(english, ["I've been to ～", "I have been to ～"]), expand(simplified, ["我去过～"]), expand(traditional, ["我去過～"]),
      ["have been to は訪れた経験です。今もそこにいるとは限りません。", "動詞「去」の後ろの「过」が、以前行った経験を表します。", "動詞「去」の後ろの「過」が、以前行った経験を表します。"]);
  }

  const route = ["Let me check the route.", "我查一下路线。", "我查一下路線。", "経路を確認しますね。"];
  for (const [place, english, simplified, traditional] of [
    ["空港", "airport", "机场", "機場"], ["駅", "station|train station", "车站|火车站", "車站|火車站"],
    ["学校", "school", "学校", "學校"]
  ]) {
    add(expand(place, ["このバスは～に行きますか？", "このバスは～まで行きますか？", "このバスは～へ行きますか？"]),
      expand(english, ["Does this bus go to the ～?", "Does this bus take me to the ～?", "Will this bus take me to the ～?"]),
      expand(simplified, ["这辆公交车去～吗？", "这辆巴士去～吗？", "这趟车到～吗？", "这辆公共汽车去～吗？", "这辆车到～吗？"]),
      expand(traditional, ["這輛公車去～嗎？", "這班公車到～嗎？", "這輛巴士去～嗎？", "這輛公共汽車去～嗎？", "這輛車到～嗎？"]),
      "乗る前に、このバスで目的地へ行けるか確認します。出発時刻や乗り場を尋ねる文ではありません。", route);
  }
  add("このバスは空港には行かないんですよね？|このバスは空港に行かないんですよね？",
    "This bus doesn't go to the airport, does it?|This bus doesn't go to the airport, right?",
    "这辆公交车不去机场吧？|这辆巴士不去机场吧？", "這輛公車不去機場吧？|這輛巴士不去機場吧？",
    ["行かないと思って、文末で確認しています。返事は Yes, it does なら行く、No, it doesn't なら行かない、です。",
      "「不去」で行かないという見込みを示し、文末の「吧」で確認します。行き先を断定した文ではありません。",
      "「不去」で行かないという見込みを示し、文末の「吧」で確認します。行き先を断定した文ではありません。"], route);
  add("ここで乗り換えなくても、タイパまで行けますか？|ここで乗り換えなくてもタイパまで行けますか？",
    "Can I go to Taipa without transferring here?|Can I get to Taipa without changing here?",
    "不用在这里换乘也能到氹仔吗？|不在这里换车也能到氹仔吗？", "不用在這裡轉車也能到氹仔嗎？|不在這裡換車也能到氹仔嗎？",
    "「ここでの乗り換え」が不要か尋ねています。経路全体で一度も乗り換えないと決めつけないのがポイントです。", route);
  add("香港行きではなく、マカオ行きのフェリーに乗りたいです。|香港行きではなくマカオ行きのフェリーに乗りたいです。",
    "I want to take the ferry to Macao, not Hong Kong.|I want to take a ferry to Macau, not to Hong Kong.|I'd like to take the ferry to Macau, not Hong Kong.",
    "我想坐去澳门的渡轮，而不是去香港的。|我想坐去澳门的渡轮，不是去香港的。", "我想坐去澳門的渡輪，而不是去香港的。|我想坐去澳門的渡輪，不是去香港的。",
    "行き先を取り違えないよう、希望するマカオ行きと、希望しない香港行きを対比します。逆方向の便の話ではありません。",
    ["To Macau, right?", "是去澳门，对吗？", "是去澳門，對嗎？", "マカオ行きですね？"]);
  add("マカオから香港に行って、今日中に戻る予定です。|マカオから香港に行って今日中に戻る予定です。",
    "I'm going to Hong Kong from Macau and I'm going back today.|I plan to go from Macau to Hong Kong and return today.",
    "计划从澳门到香港，今天之内回来。|我打算从澳门去香港，今天之内回来。", "計劃從澳門到香港，今天之內回來。|我打算從澳門去香港，今天之內回來。",
    "出発地と行き先を伝えた後、今日中に戻る予定を添えます。すでに戻ったという報告ではありません。",
    ["What time do you plan to be back?", "你打算几点回来？", "你打算幾點回來？", "何時に戻る予定ですか？"]);
  add("帰りのバスの予約だけ取り消したいです。|帰りのバスの予約だけキャンセルしたいです。",
    "I would like to cancel only the return bus reservation.|I'd like to cancel just the return bus reservation.",
    "我只想取消回程巴士的预订。|我只想取消回程巴士的预约。", "我只想取消回程巴士的預訂。|我只想取消回程巴士的預約。",
    "取り消したい範囲を帰りの便だけに絞ります。依頼の段階で、取り消しが済んだわけではありません。",
    ["Just the return trip, right?", "只取消回程，对吗？", "只取消回程，對嗎？", "取り消すのは帰りだけですね？"]);
  add("帰りのバスの予約だけ取り消したいです。", "", "我想取消回程巴士的预约。", "我想取消回程巴士的預約。",
    "「想取消」は取り消したいという希望です。「だけ」が明示されていないため、対象を帰りの便に限るなら「只」を「想」の前に置けます。");

  const nextStop = ["The next stop, right?", "下一站，对吗？", "下一站，對嗎？", "次の停留所ですね？"];
  const secondStop = ["So, two more stops?", "还有两站，对吗？", "還有兩站，對嗎？", "あと二つ先ですね？"];
  for (const [place, english, simplified, traditional] of [
    ["次", "stop", "站", "站"], ["次の停留所", "stop", "站", "站"], ["次の駅", "station|stop", "站", "站"],
    ["次のバス停", "bus stop|stop", "个公交车站|个公交站|个巴士站|站", "個公車站|個巴士站|站"]
  ]) {
    add(expand(place, ["～で降ります", "私は～で降ります", "～で降りる予定です", "～で下車します"]),
      expand(english, ["I'll get off at the next ～", "I will get off at the next ～", "I'm getting off at the next ～", "I get off at the next ～"]),
      expand(simplified, ["我在下一～下车", "我下一～下车", "我到下一～下车", "我下一～要下车"]),
      expand(traditional, ["我在下一～下車", "我下一～下車", "我到下一～下車", "我下一～要下車"]),
      "自分が次に止まるところで降りると伝えます。相手に降りるよう指示する文ではありません。",
      place === "次の駅" || place === "次" ? ["The next one, right?", "下一站，对吗？", "下一站，對嗎？", "次ですね？"] : nextStop);
  }
  add("次の次で降ります|次の次の停留所で降ります|次の次のバス停で降ります|私は次の次のバス停で降ります",
    "I'm getting off at the stop after next|I'll get off at the stop after next|I'll get off at the bus stop after next",
    "我在下下站下车|我在下下个公交车站下车|我在再下一站下车", "我在下下站下車|我在下下個公車站下車|我在再下一站下車",
    ["the stop after next は次を一つ通り過ぎた先です。the next stop とは一つ違います。", "「下下」「再下」は、次ではなくもう一つ先を指します。", "「下下」「再下」は、次ではなくもう一つ先を指します。"], secondStop);
  add("次ではなく、その次の停留所で降ります。|次ではなくその次の停留所で降ります。",
    "I'm getting off at the stop after next, not the next one.",
    "我不是下一站下车，是再下一站下车。|我不是在下一站下车，而是在下下站下车。", "我不是下一站下車，是再下一站下車。|我不是在下一站下車，而是在下下站下車。",
    "「次」を否定して、降りるのはその一つ先だと言い直します。否定がかかる場所を聞き分けましょう。", secondStop);
  add("あと一駅で降りる予定です|あと1駅で降りる予定です", "I'm planning to get off in one stop|I'll get off in one stop",
    "计划再过一站下车。|我打算再过一站下车。", "計劃再過一站下車。|我打算再過一站下車。",
    "今いる場所から残り一駅を数え、自分がどこで降りる予定か伝えます。", ["One more stop?", "还有一站吗？", "還有一站嗎？", "あと一駅ですか？"]);
  add("あと二駅で降りる予定です|あと2駅で降りる予定です", "I'm planning to get off in two stops|I'll get off in two stops",
    "计划再过两站下车。|我打算再过两站下车。", "計劃再過兩站下車。|預計還有兩站下車。|我打算再過兩站下車。",
    "今いる場所から二駅先で降りる予定を伝えます。途中の一駅目では降りません。", secondStop);
  add("あと一駅で降りる予定です|あと1駅で降りる予定です", "I'm planning to get off at one more stop.", "", "",
    "I'm planning to は予定を示します。「今から一駅先」は at one more stop より in one stop が明確です。");
  add("あと二駅で降りる予定です|あと2駅で降りる予定です", "I'm planning to get off at two more stations.", "", "",
    "I'm planning to は予定を示します。at は降りる場所を指すため、「あと二駅で」なら in two stops が明確です。");
  const remind = ["Sure, I'll let you know.", "好，到时候我提醒你。", "好，到時候我提醒你。", "はい、そのときにお知らせしますね。"];
  add("一つ先の停留所で降りたいのですが、着いたら教えてもらえますか？|次の停留所で降りたいのですが、着いたら教えてもらえますか？",
    "Please let me know when we reach the next stop. I'm getting off there.|I'd like to get off at the next stop. Could you let me know when we get there?",
    "到下一站请提醒我，我要下车。|我想在前面一个车站下车，到了之后可以告诉我吗？", "到下一站請提醒我，我要下車。|我想在前面一個車站下車，到了之後可以告訴我嗎？",
    "自分が次で降りたいと伝え、到着したときに声をかけてもらえるか尋ねます。", remind);
  add("二つ先の停留所で降りたいのですが、着いたら教えてもらえますか？|次の次の停留所で降りたいのですが、着いたら教えてもらえますか？",
    "Please let me know when we reach the stop after next. I'm getting off there.|I'd like to get off two stops from here. Could you let me know when we get there?",
    "到下下站请提醒我，我要下车。|我想在前面两个车站下车，到了之后可以告诉我吗？", "到下下站請提醒我，我要下車。|我想在前面兩個車站下車，到了之後可以告訴我嗎？",
    "降りたいのは二つ先です。到着したら知らせてほしいと頼みます。", remind);

  add("今何時ですか？|今は何時ですか？|今、何時ですか？|今何時？|何時ですか？",
    "What time is it?|What time is it now?|What's the time?|What time is it right now?",
    "现在几点？|现在几点了？|现在是几点？|现在几点钟？|几点了？", "現在幾點？|現在幾點了？|現在是幾點？|現在幾點鐘？|幾點了？",
    "今の時刻を聞くときの言い方です。行事の開始時刻なら、何の時刻かも添えます。", check);
  add("何時に会いましょうか？|何時に待ち合わせましょうか？|何時に待ち合わせますか？",
    "What time shall we meet?|What time should we meet?|What time are we meeting?",
    "我们几点见面？|我们几点见？|我们几点碰面？", "我們幾點見面？|我們幾點見？|我們幾點碰面？",
    "会うことを前提に時刻を相談します。相手に都合のよい時間を聞き返すこともできます。",
    ["What time works for you?", "你几点方便？", "你幾點方便？", "何時なら都合がいいですか？"]);
  add("どこで会いましょうか？|どこで待ち合わせましょうか？|どこで待ち合わせますか？",
    "Where shall we meet?|Where should we meet?|Where are we meeting?",
    "我们在哪里见面？|我们在哪儿见？|我们在哪儿碰面？", "我們在哪裡見面？|我們在哪兒見？|我們在哪兒碰面？",
    "待ち合わせる場所を相談します。広い場所なら、入口などの目印も決めると見つけやすくなります。",
    ["How about the entrance?", "在门口怎么样？", "在門口怎麼樣？", "入口はどうですか？"]);
  add("授業は何時からですか？|授業は何時に始まりますか？|授業は何時から始まりますか？",
    "What time does class start?|What time does the class start?|What time does class begin?|What time is class?",
    "几点上课？|课几点开始？|几点开始上课？", "幾點上課？|課幾點開始？|幾點開始上課？",
    "授業が始まる時刻を確認します。教室に何時までに着けばいいかを知りたいときに使えます。", check);
  add("授業は何時に終わりますか？|授業は何時までですか？",
    "What time does class end?|What time does the class end?|What time does class finish?|What time is class over?",
    "几点下课？|课几点结束？", "幾點下課？|課幾點結束？",
    "授業が終わる時刻を尋ねます。授業の長さや開始時刻を尋ねる文とは異なります。", check);
  for (const [vehicle, english, simplified, traditional] of [
    ["バス", "bus", "下一班公交车|下一班巴士", "下一班公車|下一班巴士"],
    ["電車", "train", "下一班电车|下一班火车|下一趟列车", "下一班電車|下一班火車|下一班列車"]
  ]) {
    add(expand(vehicle, ["次の～は何時に出ますか？", "次の～は何時に出発しますか？"]),
      expand(english, ["What time does the next ～ leave?", "What time does the next ～ depart?"]),
      expand(simplified, ["～几点发车？", "～几点开？"]), expand(traditional, ["～幾點發車？", "～幾點開？"]),
      "次の便の出発時刻を確認します。目的地への到着時刻とは違うので、時刻表を見るときに区別しましょう。", check);
  }

  const meetingDays = [
    ["", "", ""], ["今日", "today", "今天"], ["明日", "tomorrow", "明天"], ["あした", "tomorrow", "明天"],
    ["明後日", "the day after tomorrow", "后天", "後天"], ["あさって", "the day after tomorrow", "后天", "後天"]
  ];
  const hours = ["", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "十一", "十二"];

  function meeting(phrase, index, translation) {
    const parts = /^(?:(今日|明日|あした|明後日|あさって)の?)?(午前|午後)?([1-9]|1[0-2]|[一二三四五六七八九十]{1,2})時(半|30分|三十分)?に,?(ここで|駅で)?(会いませんか|待ち合わせませんか|会いましょう|待ち合わせましょう)(\?)?$/u.exec(phrase);
    if (!parts) return null;
    const [, day = "", period = "", clock, half, place, ending, question] = parts;
    const hour = Number(clock) || hours.indexOf(clock);
    const invite = ending.endsWith("ませんか");
    if (hour < 1 || (hour === 12 && period) || (question && !invite)) return none;
    const date = meetingDays.find(entry => entry[0] === day);
    if (index === 0) {
      const where = place === "ここで" ? " here" : place ? " at the station" : "";
      const suffix = period === "午前" ? "am|a.m." : period ? "pm|p.m." : "";
      const time = half ? hour + ":30" : hour + "|" + hour + ":00";
      const moments = expand(time, suffix ? suffix.split("|").flatMap(marker => ["～ " + marker, "～" + marker]) : ["～"]);
      const when = date[1] ? ["at ～ " + date[1], date[1] + " at ～"] : ["at ～"];
      const starts = invite ? ["Would you like to meet", "Shall we meet", "Do you want to meet"] : ["Let's meet"];
      const choices = expand(expand(moments, when), starts.map(start => start + where + " ～" + (invite ? "?" : "")));
      if (!variants(choices).has(translation)) return none;
    } else {
      const where = place === "ここで" ? (index === 1 ? "在这里" : "在這裡") : place ? (index === 1 ? "在车站" : "在車站") : "";
      const point = index === 1 ? "点" : "點";
      const numbers = hour === 2 ? (index === 1 ? "两|2" : "兩|2") : hours[hour] + "|" + hour;
      const periodName = period === "午前" ? "上午" : period ? "下午" : "";
      const moment = (date[index + 1] || date[2]) + periodName + "～" + point + (half ? "半" : "") + where;
      const patterns = index === 1
        ? (invite ? ["～见面怎么样？", "我们～见面好吗？", "要不要～见面？"] : ["我们～见面吧", "～见面吧"])
        : (invite ? ["～見面怎麼樣？", "我們～見面好嗎？", "要不要～見面？"] : ["我們～見面吧", "～見面吧"]);
      const choices = expand(numbers, patterns.map(pattern => pattern.replace("～", moment)));
      if (!variants(choices).has(translation)) return none;
    }
    const context = invite ? "待ち合わせの候補を出し、相手の都合を尋ねます。" : "会う時刻を提案します。";
    return describe(index, context + (index === 0 ? "時刻の前には at を置きます。" : "時刻を先に示し、その後に会う動作を置きます。"),
      ["That works for me.", "这个时间我可以。", "這個時間我可以。", "その時間なら大丈夫です。"]);
  }

  add("窓側の席が空いたら、移ってもいいですか？|窓側の席が空いたら移ってもいいですか？",
    "If a window seat is available, can I move?|If a window seat becomes available, can I move?|Can I move to a window seat if one becomes available?",
    "如果靠窗的座位空着的话，可以换一下吗？|如果有靠窗的空位，我可以换过去吗？",
    "如果靠窗的座位空著的話，可以換一下嗎？|如果有靠窗的空位，我可以換過去嗎？",
    "席に空きがあることを条件に、移動の許可を求めます。今すぐ空いていると決めつけていません。",
    ["Let me see if there's one available.", "我看看有没有空位。", "我看看有沒有空位。", "空席があるか見てみますね。"]);
  add("お水をください|水をください|お水をお願いします|お水ください|お水をいただけますか？|お水をもらえますか？",
    "Water, please|Some water, please|Could I have some water, please?|Can I have some water?|Could I get some water?|Please give me some water|Could I have some water?",
    "请给我水|请给我一些水|请给我点水|给我点水好吗？|可以给我一些水吗？", "請給我水|請給我一些水|請給我點水|給我點水好嗎？|可以給我一些水嗎？",
    "食事中などに水を頼むひと言です。温度や氷の有無も希望があれば別に伝えます。",
    ["Would you like ice?", "要加冰吗？", "要加冰嗎？", "氷を入れますか？"]);
  add("お水を一杯ください|水を一杯ください|お水を1杯ください|お水を一杯お願いします",
    "A glass of water, please|Could I have a glass of water?|Can I have a glass of water, please?|Please give me a glass of water",
    "请给我一杯水|来一杯水|麻烦给我一杯水", "請給我一杯水|來一杯水|麻煩給我一杯水",
    ["水そのものではなく、a glass of でグラス一杯分を数えます。", "「一杯」を「水」の前に置いて一杯分を頼みます。", "「一杯」を「水」の前に置いて一杯分を頼みます。"],
    ["One glass of water, right?", "一杯水，对吗？", "一杯水，對嗎？", "お水を一杯ですね？"]);
  add("氷なしでお願いします|氷は入れないでください|氷なしで", "No ice, please|Without ice, please|Please don't add ice",
    "请不要加冰|不要加冰|不要冰|去冰|不加冰", "請不要加冰|不要加冰|不要冰|去冰|不加冰",
    "飲み物を注文するとき、氷を入れないよう頼みます。氷を少なくする注文とは違います。",
    ["Okay, no ice.", "好的，不加冰。", "好的，不加冰。", "はい、氷なしですね。"]);
  add("メニューをください|メニューをお願いします|メニューを見せてください",
    "Can I see the menu?|Could I see the menu?|May I see the menu?|The menu, please|A menu, please",
    "请给我菜单|请给我看一下菜单|可以看一下菜单吗？", "請給我菜單|請給我看一下菜單|可以看一下菜單嗎？",
    "注文を決める前に、店員にメニューを頼みます。", ["Here you are.", "给您。", "給您。", "はい、どうぞ。"]);
  add("これはいくらですか？|これいくらですか？|これはおいくらですか？",
    "How much is this?|How much does this cost?|What's the price of this?", "这个多少钱？|这个要多少钱？|这多少钱？", "這個多少錢？|這個要多少錢？|這多少錢？",
    "値段を知りたいものを指して尋ねます。買うと決める前にも使えます。", check);
  add("お会計お願いします|お会計をお願いします|会計をお願いします|お勘定をお願いします",
    "Check, please|The check, please|The bill, please|Can I have the bill, please?|Could we have the check, please?|Could I have the bill?",
    "请结账|麻烦结账|买单|请买单|麻烦买单", "請結帳|麻煩結帳|買單|請買單|麻煩買單",
    "食事が済んで、支払いをしたいときに店員へ声をかけます。支払い方法はまだ指定していません。",
    ["How would you like to pay?", "您想怎么付款？", "您想怎麼付款？", "お支払い方法はどうなさいますか？"]);
  add("カードで払えますか？|カードで支払えますか？|カードは使えますか？|カード使えますか？|カードで支払いできますか？",
    "Can I pay by card?|Can I pay with a card?|Do you take cards?|Do you accept cards?",
    "可以刷卡吗？|能刷卡吗？|我可以刷卡吗？|可以用卡支付吗？", "可以刷卡嗎？|能刷卡嗎？|我可以刷卡嗎？|可以用卡支付嗎？",
    "会計の前にカード払いが可能か確認します。使えるカードの種類はこの質問だけではわかりません。",
    ["Which card would you like to use?", "您想用哪张卡？", "您想用哪張卡？", "どのカードをお使いですか？"]);
  add("袋はいりません|袋は要りません|袋はいらないです|袋は必要ありません",
    "I don't need a bag|No bag, thanks|No bag, thank you|I don't need a bag, thank you",
    "我不需要袋子|不用袋子|不要袋子|不用袋子，谢谢", "我不需要袋子|不用袋子|不要袋子|不用袋子，謝謝",
    "レジで袋を断るときに使います。不要なのは袋で、商品を断る意味ではありません。",
    ["Okay, no bag.", "好的，不用袋子。", "好的，不用袋子。", "はい、袋なしですね。"]);
  add("これは香港ドルですか、マカオパタカですか？|これは香港ドルですか？それともマカオパタカですか？",
    "Is this in Hong Kong dollars or Macanese patacas?|Is this in Hong Kong dollars or Macau patacas?|Is this a Hong Kong dollar or a Macanese pataca?",
    "这是港币还是澳门元？|这是港币还是澳门币？|这是港币还是澳门帕塔卡？", "這是港幣還是澳門元？|這是港幣還是澳門幣？|這是港幣還是澳門帕塔卡？",
    ["or で二つの通貨を並べ、どちらかを尋ねます。為替レートを聞く文ではありません。",
      "「还是」で二つの通貨をつなぎ、どちらかを尋ねます。", "「還是」で二つの通貨をつなぎ、どちらかを尋ねます。"], check);
  add("これは香港ドルですか、マカオパタカですか？", "Is this Hong Kong dollar or Macau pataca?", "", "",
    "or で二つの候補を示しています。表示金額の通貨を聞くなら、in と複数形を使って in Hong Kong dollars or Macanese patacas と言えます。");
  add("お釣りはマカオパタカでお願いできますか？|おつりはマカオパタカでお願いできますか？",
    "Could I get my change in Macanese patacas?|Can I get my change in Macau patacas?",
    "可以用澳门元给我找零吗？|可以用澳门帕塔卡找零钱吗？|可以用澳门币找零吗？", "可以用澳門元給我找零嗎？|可以用澳門帕塔卡找零錢嗎？|可以用澳門幣找零嗎？",
    "支払いに使う通貨ではなく、受け取るお釣りの通貨を指定します。対応できるかを尋ねる言い方です。", check);
  add("香港ドルで払って、お釣りはマカオパタカでもらえますか？|香港ドルで払ってお釣りはマカオパタカでもらえますか？",
    "Can I pay in Hong Kong dollars and get change in Macau pataca?|Can I pay in Hong Kong dollars and get my change in Macanese patacas?",
    "用港币支付，找零是澳门币吗？|我可以用港币付款，用澳门币找零吗？", "用港幣支付，找零是澳門幣嗎？|我可以用港幣付款，用澳門幣找零嗎？",
    "支払いは香港ドル、受け取るお釣りはマカオパタカと、通貨を分けて尋ねます。レートや可否を断定してはいません。", check);

  add("前にもここで買ったことがあります。|以前にもここで買ったことがあります。", "I've bought it here before.|I have bought it here before.|I've bought this here before.",
    "以前也在这里买过。|我以前也在这里买过。", "以前也在這裡買過。|我以前也在這裡買過。",
    ["have と bought の組み合わせで、以前ここで買った経験を伝えます。before は特定の日付を示しません。",
      "「在这里」が買った場所、「买过」の「过」が過去の経験を示します。", "「在這裡」が買った場所、「買過」の「過」が過去の経験を示します。"],
    ["What did you buy last time?", "上次买了什么？", "上次買了什麼？", "前回は何を買いましたか？"]);
  add("彼に渡すのではなく、私に返してください。", "Please give it back to me, not to him.",
    "请不要交给他，请还给我。|请还给我，不要交给他。", "請不要交給他，請還給我。|請還給我，不要交給他。",
    "受け取るのは彼ではなく話し手です。ただ渡すのではなく、元の持ち主に返すという違いも伝えます。",
    ["Back to you, right?", "是还给你，对吗？", "是還給你，對嗎？", "あなたに返すんですね？"]);
  add("彼に渡すのではなく、私に返してください。", "Please return it to me, not give it to him.", "不要给他，还给我。", "不要給他，還給我。",
    ["return it to me が返却の依頼です。not の後ろはしないでほしい動作です。",
      "「不要」で彼に渡すことを止め、「还给我」で自分への返却を求めます。「请」がないぶん直接的です。",
      "「不要」で彼に渡すことを止め、「還給我」で自分への返却を求めます。「請」がないぶん直接的です。"]);
  add("毎週ではなく、隔週でお願いします。|毎週ではなく隔週でお願いします。",
    "Please do it every other week, not every week.|Every other week, please, not every week.",
    "请隔周一次，不要每周一次。", "請隔週一次，不要每週一次。",
    ["every other week は一週間おきです。最初にどの週から始めるかは別に相談します。",
      "「隔周」は一週間おきのことです。最初の週は別に相談します。", "「隔週」は一週間おきのことです。最初の週は別に相談します。"],
    ["Which week should we start?", "从哪一周开始？", "從哪一週開始？", "どの週から始めますか？"]);
  add("毎週ではなく、隔週でお願いします。", "", "不是每周，而是隔周。", "不是每週，而是隔週。",
    "「不是…而是…」は前を否定し、後ろで言い直す形です。頻度を訂正していますが、依頼の丁寧さまでは明示されていません。");
  add("鍵を部屋の中に置いたまま、ドアを閉めてしまいました。",
    "I left the key in the room and closed the door.|I left my key in the room and closed the door.",
    "把钥匙放在房间里，把门关上了。", "把鑰匙放在房間裡，把門關上了。",
    ["left は鍵を残したことを表し、and で次の動作を続けます。閉めたことと、鍵がかかったことは別です。",
      "「把」の後に動作の対象を置いています。「关上了」は閉めたことを表し、施錠や不注意までは示しません。",
      "「把」の後に動作の対象を置いています。「關上了」は閉めたことを表し、施錠や不注意までは示しません。"]);
  add("すぐ対応できますが、今日中に完了できるという意味ではありません。",
    "We can respond immediately, but it does not mean that it can be completed today.",
    "虽然可以马上处理，但并不意味着今天之内可以完成。", "雖然可以馬上處理，但並不意味著今天之內可以完成。",
    ["does not mean が否定するのは後半の解釈です。すぐに対応できても、今日中の完了を約束したわけではありません。",
      "「虽然…但…」で二つの内容を対比します。今日中の完了を保証しないことと、完了できないことは別です。",
      "「雖然…但…」で二つの内容を対比します。今日中の完了を保証しないことと、完了できないことは別です。"]);
  add("この件はまだ決定ではないので、社外には伝えないでください。",
    "This matter has not yet been decided, so please do not tell anyone outside the company.", "", "",
    "not yet はまだ未決定という状態です。so の後の please do not で、その事情を踏まえて相手にしないよう頼んでいます。");
  add("遅れるかもしれないけど、欠席するわけじゃないです。",
    "I may be late, but I'm not absent.|I might be late, but that doesn't mean I'll be absent.",
    "虽然可能会迟到，但并不是缺席。", "雖然可能會遲到，但並不是缺席。",
    ["may や might は可能性を表します。but の後で否定しているのは欠席で、遅刻の可能性ではありません。",
      "「可能」がかかるのは遅刻です。「但」の後ろで欠席とは区別しています。",
      "「可能」がかかるのは遅刻です。「但」の後ろで欠席とは区別しています。"]);
  add("着いたら、先生ではなくホストファミリーに連絡してください。|着いたら先生ではなくホストファミリーに連絡してください。",
    "When you arrive, please contact the host family, not the teacher.",
    "到达后，请不要联系老师，而是联系寄宿家庭。", "到達後，請不要聯繫老師，而是聯繫寄宿家庭。",
    "先に到着後というタイミングを伝え、連絡する相手を先生ではなくホストファミリーと指定します。",
    ["The host family, right?", "是联系寄宿家庭，对吗？", "是聯繫寄宿家庭，對嗎？", "連絡するのはホストファミリーですね？"]);

  const shareOne = ["So, one to share?", "也就是共用一个，对吗？", "也就是共用一個，對嗎？", "一つを一緒に使うんですね？"];
  const oneEach = ["One each, right?", "每人一个，对吗？", "每人一個，對嗎？", "一人一つですね？"];
  add("二人で一つです。一人一つではありません。|2人で1つです。1人1つではありません。",
    "One for two people to share, not one each.", "两个人共用一个，不是一人一个。", "兩個人共用一個，不是一人一個。",
    "二人で共有するので合計は一つです。後半では「一人一つ」という配り方を否定しています。", shareOne);
  add("二人に一つずつです|2人に1つずつです", "Two in total, one for each person.", "一共两个，两个人一人一个。", "一共兩個，兩個人一人一個。",
    "「ずつ」は一人あたりの数です。二人それぞれに一つなので、合計二つになります。", oneEach);
  add("この地図は、二人組ごとに一枚使ってください。|この地図は二人組ごとに一枚使ってください。",
    "Please use one copy of this map per pair.|Please use one map per pair.",
    "这张地图，请每组两人用一张。|这张地图，请每两人用一张。", "這張地圖，請每組兩人用一張。|這張地圖，請每兩人用一張。",
    "地図を数える単位は一人ではなく二人組です。二人で一枚を見るよう頼みます。",
    ["One map per pair, right?", "两人一张，对吗？", "兩人一張，對嗎？", "二人で一枚ですね？"]);
  add("この地図は、一人一枚使ってください。|この地図は一人一枚使ってください。",
    "Please use one copy of this map per person.|Please use one map per person.",
    "这张地图，请每人使用一张。|这张地图，请每人用一张。", "這張地圖，請每人使用一張。|這張地圖，請每人用一張。",
    "地図を一人につき一枚ずつ使うよう頼みます。二人組で共有する場合とは違います。",
    ["One map per person, right?", "每人一张，对吗？", "每人一張，對嗎？", "一人一枚ですね？"]);
  add("二人で傘を一本借りたいです。|2人で傘を1本借りたいです。",
    "We'd like to borrow one umbrella to share.|The two of us would like to borrow one umbrella.",
    "我想两个人借一把伞。|我们两个人想借一把伞。", "我想兩個人借一把傘。|我們兩個人想借一把傘。",
    "傘を借りたいのは二人ですが、必要なのは合わせて一本です。",
    ["Just one umbrella, right?", "只要一把伞，对吗？", "只要一把傘，對嗎？", "傘は一本だけですね？"]);
  add("二人で傘を一本借りたいです。", "I'd like to borrow an umbrella for two.", "", "",
    "for two は二人用とも読めます。二人で一本を共有する点を明確にするなら one umbrella to share と言えます。");
  add("二人で傘を一本ずつ借りたいです。|2人で傘を1本ずつ借りたいです。",
    "The two of us would like to borrow one umbrella each.|We'd like to borrow two umbrellas, one each.",
    "我想两个人各借一把伞。|我们两个人想各借一把伞。", "我想兩個人各借一把傘。|我們兩個人想各借一把傘。",
    "二人がそれぞれ一本ずつ借りたいので、必要な傘は二本です。",
    ["Two umbrellas in total?", "一共两把伞吗？", "一共兩把傘嗎？", "傘は全部で二本ですか？"]);
  add("二人で傘を一本ずつ借りたいです。", "I'd like to borrow an umbrella for each of us.", "", "",
    "each of us は「私たちの一人ひとり」です。人数までは示していないので、二人と明示するなら both of us などで補います。");
  add("私たち三人でこの料理を一皿分けます。|私たち3人でこの料理を1皿分けます。",
    "The three of us will share a plate of this dish.|The three of us will share one plate of this dish.",
    "我们三个人分一盘这道菜。", "我們三個人分一盤這道菜。",
    "三人で一皿を取り分けると伝えます。三皿の注文と混同されたくないときに使えます。",
    ["One plate for three, right?", "三个人一盘，对吗？", "三個人一盤，對嗎？", "三人で一皿ですね？"]);
  add("私たち三人はこの料理を一皿ずつ頼みます。|私たち3人はこの料理を1皿ずつ頼みます。",
    "The three of us will order one plate of this dish each.", "我们三个人各点一盘这道菜。", "我們三個人各點一盤這道菜。",
    ["each が一人あたり一皿を示しています。三人なので頼むのは三皿です。", "「各」を注文の動作の前に置くと、一人ずつ頼む意味になります。", "「各」を注文の動作の前に置くと、一人ずつ頼む意味になります。"],
    ["Three plates in total?", "一共三盘吗？", "一共三盤嗎？", "合計三皿ですか？"]);
  add("二個というのは、一人分ではなく全員分の数です。", "Two is the number for everyone, not for one person.",
    "两个不是一人份，而是所有人份的数量。", "兩個不是一人份，而是所有人份的數量。",
    "否定するのは一人分という読み方です。二個は全員分の合計で、各自への分け方は示していません。");
  add("二個というのは、全員分ではなく一人分の数です。", "Two is the number for one person, not for everyone.",
    "所谓两个，不是所有人的份，而是一个人的份数。", "所謂兩個，不是所有人的份，而是一個人的份數。",
    "否定するのは全員分という読み方です。二個は一人分で、全体の個数は人数によって変わります。");

  const sensitiveJapanese = /危険|危な|あぶな|安全|助け|たすけ|緊急|救急|避難|警察|通報|火事|災害|地震|事故|けが|ケガ|怪我|痛|苦し|出血|病|医[者師療]|薬|くすり|アレルギー|体調|熱が|発熱|吐|呼吸|意識|妊娠|発作|毒|死|殺|自傷|暴力|襲|殴|脅|恐喝|怖|痴漢|性[的交]|銃|刃物|爆[弾発]|盗|詐欺|違法|酔|飲酒|個人情報|暗証|パスワード|認証|カード番号|口座|送金|振込|住所|連絡先|電話番号|携帯番号|メールアドレス|身分証|学生番号|旅券|パスポート|本名|氏名/u;
  const sensitiveEnglish = /\b(?:danger\w*|safe\w*|unsafe|emergenc\w*|ambulance|police|fire|accident|hurt|injur\w*|pain\w*|sick|hospital|doctor|medical|medicine|medication|pills?|drugs?|allerg\w*|bleed\w*|breath\w*|poison\w*|die|dying|dead|suicid\w*|kill\w*|attack\w*|violence|weapon\w*|bomb\w*|guns?|knif\w*|fear|scared|illegal|stolen|password|pin|passport|address|e-?mail|phone number|bank account|card number)\b/u;
  const sensitiveChinese = /危[险險]|安全|救[命護护急]|[紧緊]急|[报報]警|警察|火[災灾]|事故|受[傷伤]|痛|[医醫药藥]|病|[过過]敏|呼吸|出血|中毒|死|[杀殺]|暴力|[枪槍]|爆炸|害怕|[偷盗盜]|密[码碼]|[护護]照|地址|[电電][话話][号號]|[账帳户戶][号號]/u;
  const simplifiedOnly = /[吗么这边个们儿里时点钟间门开关书车请说话没过会还让来为见问学帮写听读买钱张两几饭馆岁师课务机验预订发带从进远迟样对给动后办换觉楼层刚场库网线码应证变备联络笔电号块价单离选报处图类规题谢贵双难论认习风页纸复传坏练礼爱头长约业阵装运节区厅灯识队签气谁]/u;
  const traditionalOnly = /[嗎麼這邊個們兒裡裏時點鐘間門開關書車請說話沒過會還讓來為見問學幫寫聽讀買錢張兩幾飯館歲師課務機驗預訂發帶從進遠遲樣對給動後辦換覺樓層剛場庫網線碼應證變備聯絡筆電號塊價單離選報處圖類規題謝貴雙難論認習風頁紙複傳壞練禮愛頭長約業陣裝運節區廳燈識隊簽氣誰]/u;

  function usableText(phrase, index, translation) {
    if (phrase.length < 3 || translation.length < 3 || !/[ぁ-ん]/u.test(phrase) ||
        !/^[ぁ-んァ-ヶー一-鿿々0-9a-z ,:・]+[?]?$/u.test(phrase) ||
        /[0-9]{4}|[0-9][- ]+[0-9]|[0-9]{2,}[:][0-9]{3}/u.test(phrase + " " + translation) ||
        sensitiveJapanese.test(phrase) || /^(?:よろしく|宜しく|どうぞよろしく|大丈夫|結構|けっこう|いいです|遠慮|お構いなく)/u.test(phrase)) return false;
    if (index === 0) {
      return /^[a-z0-9][a-z0-9 ,':-]*\??$/u.test(translation) && /[a-z]+ [a-z0-9]+/u.test(translation) &&
        !/^(?:(?:can|could|would) you please|(?:can|could|may) i|please|where is|what time is)\??$/u.test(translation) &&
        !sensitiveEnglish.test(translation) && !/\b(?:no|not|never|none|nothing|neither|nor|without|except|unless|instead|nobody|nowhere|hardly|refuse|avoid|decline|stop after next)\b|n't\b/u.test(translation.replace(/^why don't we /u, ""));
    }
    return /^[一-鿿0-9,:]+[?]?$/u.test(translation) && /[一-鿿]{2}/u.test(translation) &&
      !(index === 1 ? traditionalOnly : simplifiedOnly).test(translation) && !sensitiveChinese.test(translation) &&
      !/唔|嘅|冇|喺|[不没沒無无]|禁止|拒[绝絕]|[别別](?:再|去|来|來|把|在|[给給])|下下|再下一/u.test(
        translation.replace(/可不可以|能不能|要不要|有[没沒]有|是不是|想不想|方不方便/gu, ""));
  }

  const anchors = [
    [/明後日|あさって/u, /\bday after tomorrow\b/u, /[后後]天/u],
    [/明日|あした|あす/u, /\btomorrow\b/u, /明天|明早|明晚/u],
    [/今日|きょう/u, /\btoday\b|\btonight\b|\bthis (?:morning|afternoon|evening)\b/u, /今天|今[早午晚]/u],
    [/昨日|きのう/u, /\byesterday\b|\blast night\b/u, /昨天|昨晚/u],
    [/来週/u, /\bnext week\b/u, /下(?:个|個)?[周週]|下(?:个|個)?星期/u],
    [/今週/u, /\bthis week\b/u, /[这這本](?:个|個)?(?:[周週]|星期)/u],
    [/先週/u, /\blast week\b/u, /上(?:个|個)?(?:[周週]|星期)/u],
    [/週末/u, /\bweekends?\b/u, /[周週]末/u],
    [/午前|朝[のにから]/u, /\bam\b|\bmorning\b|[0-9]am\b/u, /早上|上午|早晨|明早/u],
    [/午後|夕方/u, /\bpm\b|\bafternoon\b|\bevening\b|[0-9]pm\b/u, /下午|傍晚|晚上/u],
    [/だけ|のみで/u, /\b(?:only|just|alone)\b/u, /只|光|仅|僅|就好/u],
    [/ずつ|それぞれ/u, /\b(?:each|apiece|per|every)\b/u, /各|每|一人/u],
    [/一緒|いっしょ/u, /\b(?:together|with me|with us|join|along)\b|^let's\b/u, /一起|一[块塊]|一同/u],
    [/もう一度|もう一回/u, /\b(?:again|repeat|once more|one more time)\b/u, /再|重[复複]/u],
    [/右(?:に|へ|側|手|折|の)/u, /\bright\b/u, /右/u],
    [/左(?:に|へ|側|手|折|の)/u, /\bleft\b/u, /左/u],
    [/入口|入り口/u, /\b(?:entrance|way in|entry)\b/u, /入口|[门門]口/u],
    [/出口/u, /\b(?:exit|way out)\b/u, /出口/u],
    [/空港/u, /\bairport\b/u, /[机機][场場]/u],
    [/図書館/u, /\blibrar(?:y|ies)\b/u, /[图圖][书書][馆館]/u],
    [/宿題/u, /\b(?:homework|assignments?)\b/u, /作[业業]|功[课課]/u],
    [/教室/u, /\b(?:classroom|class|room)\b/u, /教室|[课課]室/u],
    [/駅/u, /\b(?:station|stop)\b/u, /站/u],
    [/バス(?:に|で|を|の|停|は|が)/u, /\b(?:bus|buses|coach)\b/u, /巴士|公交|公[车車]|[车車]站|公共汽[车車]/u],
    [/電車/u, /\b(?:train|subway|metro|tram)\b/u, /[电電火列][车車]|地[铁鐵]|捷[运運]/u],
    [/英語/u, /\benglish\b/u, /英[语語文]/u],
    [/中国語/u, /\b(?:chinese|mandarin)\b/u, /中文|[汉漢华華][语語]|普通[话話]/u],
    [/開けて/u, /\b(?:open|unlock)\b/u, /[开開]/u],
    [/閉めて/u, /\b(?:close|shut)\b/u, /[关關]/u],
    [/借り/u, /\b(?:borrow|lend|rent|check out|use)\b/u, /借|租/u],
    [/降り/u, /\b(?:get off|getting off|leave|exit)\b/u, /下[车車]|下站/u]
  ];
  const weekdays = [
    ["月", "monday", "一"], ["火", "tuesday", "二"], ["水", "wednesday", "三"], ["木", "thursday", "四"],
    ["金", "friday", "五"], ["土", "saturday", "六"], ["日", "sunday", "日天"]
  ];

  function consistent(phrase, text, english) {
    if (/次の次|次では|その次|一つ先|二つ先|遠慮|辞退|保留|どころか|わけで|とは限|なくて|なければ|なきゃ|ちゃだめ|ちゃダメ|いけな|控えて|以外|禁止|やめ|中止|取り消|キャンセル|なくし/u.test(phrase)) return false;
    if (/(?:もし|たら|ならば)/u.test(phrase) && !(english ? /\b(?:if|when|once|after)\b/u : /如果|要是|的[话話]|以后|以後|之后|之後|就/u).test(text)) return false;
    const base = phrase.replace(/(?:ませんか|ない\?)\??$/u, "");
    if (/ない|ません|なく|なかった|なさそう|ならず|ずに|じゃな|ではな|ぬよう|ダメ|無理|不要|だめ/u.test(base)) return false;
    const content = phrase.replace(/いただけ(?:ます|ません|る)/gu, "");
    for (const [japanese, englishForm, chineseForm] of anchors) {
      if (japanese.test(content) && !(english ? englishForm : chineseForm).test(text)) return false;
    }
    for (const [day, name, number] of weekdays) {
      if (!phrase.includes(day + "曜")) continue;
      if (english ? !text.includes(name) : !new RegExp("(?:星期|周|週|[礼禮]拜)[" + number + "]", "u").test(text)) return false;
    }
    return true;
  }

  const digits = "零一二三四五六七八九";
  const smallNumbers = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
    "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"];
  const tens = ["", "", "twenty", "thirty", "forty", "fifty"];

  function number(value) {
    if (/^[0-9]+$/u.test(value)) return Number(value);
    const normalized = value.replace(/[两兩]/gu, "二");
    if (normalized.length === 1 && digits.includes(normalized)) return digits.indexOf(normalized);
    const decimal = /^([一二三四五六七八九])?十([一二三四五六七八九])?$/u.exec(normalized);
    if (!decimal) return -1;
    return (decimal[1] ? digits.indexOf(decimal[1]) : 1) * 10 + (decimal[2] ? digits.indexOf(decimal[2]) : 0);
  }

  function numericText(text, english) {
    if (!english) {
      return text.replace(/[零一二两兩三四五六七八九十]{1,3}(?=点|點|分|小[时時]|[个個]|人|位|[张張]|杯|本|件|份|次|天|晚|[层層楼樓]|[站枚])/gu,
        token => String(number(token)));
    }
    return text.replace(/\b(?:twenty|thirty|forty|fifty)(?:[- ](?:one|two|three|four|five|six|seven|eight|nine))?\b/gu, token => {
      const [tensWord, unitsWord] = token.split(/[- ]/u);
      return String(tens.indexOf(tensWord) * 10 + (unitsWord ? smallNumbers.indexOf(unitsWord) : 0));
    }).replace(/\b[a-z]+\b/gu, token => smallNumbers.includes(token) ? String(smallNumbers.indexOf(token)) : token);
  }

  function measure(phrase, text, english) {
    const clock = /([0-9一二三四五六七八九十]{1,3})時(?!間)(半|[0-9一二三四五六七八九十]{1,3}分)?/u.exec(phrase);
    const quantity = /([0-9一二三四五六七八九十]{1,3})(時間|分間?|人|名|つ|個|枚|杯|冊|泊|日間|回|階|本|件|台|皿|部|箱|袋|着|駅)/gu;
    const counts = [...phrase.replace(clock ? clock[0] : "", "").matchAll(quantity)];
    if (!clock && !counts.length) {
      if (/[0-9]/u.test(phrase + text) || /[一二三四五六七八九十]つ先/u.test(phrase)) return false;
      return "";
    }
    if (counts.length + Number(!!clock) !== 1 || /[0-9]/u.test(phrase.replace(clock ? clock[0] : counts[0][0], ""))) return false;
    const converted = numericText(text, english);
    if (clock) {
      const hour = number(clock[1]);
      const minute = !clock[2] ? 0 : clock[2] === "半" ? 30 : number(clock[2].slice(0, -1));
      if (hour < 0 || hour > 23 || minute < 0 || minute > 59 || (hour === 12 && /午[前後]/u.test(phrase))) return false;
      const found = english
        ? /(?:^| )([0-9]{1,2})(?::([0-9]{2}))?(?: ?(?:am|pm))?(?=[ ?,]|$)/u.exec(converted)
        : /([0-9]{1,2})([点點])(?:([0-9]{1,2})分|半)?/u.exec(converted);
      if (!found || /[0-9]/u.test(converted.replace(found[0], ""))) return false;
      const translatedHour = Number(found[1]);
      const translatedMinute = english ? Number(found[2] || 0) : found[0].endsWith("半") ? 30 : Number(found[3] || 0);
      const afternoon = /[0-9] ?pm\b|afternoon|evening|下午|晚上|傍晚/u.test(converted);
      if ((hour !== translatedHour && !(hour > 12 && afternoon && hour - 12 === translatedHour)) || minute !== translatedMinute) return false;
      if ((/午前/u.test(phrase) && afternoon) || (/午後/u.test(phrase) && !afternoon)) return false;
      if (!english) return found[0].endsWith("半")
        ? "「" + found[2] + "半」は、ちょうどの時刻から30分後を表します。時刻を示す数字の後に置きます。"
        : "「" + found[2] + "」は時刻の「時」です。何時間かという長さとは区別します。";
      if (/\bby [0-9]/u.test(converted) && /までに/u.test(phrase)) return "「by」の後に時刻を置くと、その時刻を期限として示せます。";
      if (/\buntil [0-9]/u.test(converted) && /まで(?!に)/u.test(phrase)) return "「until」は、その時刻まで動作や状態が続くことを表します。";
      if (/\bat [0-9]/u.test(converted)) return "「at」の後に時刻を置いて、いつのことかを示しています。";
      if (/\baround [0-9]/u.test(converted)) return "時刻の前の「around」は「〜時ごろ」。ぴったりではなく目安を伝えます。";
      return "";
    }

    const [, amount, unit] = counts[0];
    const count = number(amount);
    if (count <= 0) return false;
    const values = converted.match(/[0-9]+/gu) || [];
    if (values.length !== 1 || Number(values[0]) !== count) return false;
    const tail = converted.slice(converted.search(/[0-9]/u)).replace(/^[0-9]+ */u, "");
    if (english) {
      if (unit === "時間" && !/^hours?\b/u.test(tail)) return false;
      if (unit.startsWith("分") && !/^minutes?\b/u.test(tail)) return false;
      if (/^(?:時間|分間?|日間|泊)$/u.test(unit)) {
        if (/\bfor [0-9]/u.test(converted)) return "「for」の後の時間は、動作や滞在がどれだけ続くかを示します。";
        if (/\bin [0-9]/u.test(converted) && /あと|後に|後で/u.test(phrase)) return "「in」に時間の長さを続けると、今からどれくらい後かを示せます。";
        if (/^minutes\b/u.test(tail)) return "「minutes」は分単位の長さです。時刻そのものと区別して聞き取ります。";
        if (/^hours\b/u.test(tail)) return "「hours」は時間の長さです。何時かという時刻とは区別します。";
      }
      if (/\beach\b/u.test(text) && /ずつ|それぞれ/u.test(phrase)) return "「each」は一人ずつ・一つずつの単位を示します。合計と取り違えないようにします。";
      if (/^people\b/u.test(tail) && /人|名/u.test(unit)) return "「people」は人を数えるときの複数形です。人数の後にそのまま続けられます。";
      if (/^(?:cups|glasses) of\b/u.test(tail) && unit === "杯") return "「of」の前で容器の数を、後ろで中身を示しています。";
      const plural = /^(?:tickets|copies|sheets|plates|bottles|bags|boxes|books|rooms|seats|computers|bikes|tables)\b/u.exec(tail);
      if (plural && count > 1) return "「" + plural[0] + "」は複数形です。二つ以上を数えているので、名詞の形が変わります。";
      return "";
    }
    if (unit === "時間" && !/^(?:个|個)?小[时時]/u.test(tail)) return false;
    if (unit.startsWith("分") && !/^分[钟鐘]/u.test(tail)) return false;
    const classifier = /^(?:分[钟鐘]|[个個]?小[时時]|[张張份本杯位个個件次晚层層楼樓])/u.exec(tail);
    if (!classifier) return "";
    const word = "「" + classifier[0] + "」";
    if (/分|小/u.test(classifier[0])) return word + "で時間の長さを表します。何時かを示す言い方とは異なります。";
    if (/张|張/u.test(classifier[0])) return word + "は紙や切符などを数える量詞です。数と名詞の間に置きます。";
    if (/次/u.test(classifier[0])) return word + "で動作の回数を数えます。";
    if (/位/u.test(classifier[0])) return word + "は人数を丁寧に数えるときに使う量詞です。";
    if (/楼|樓|层|層/u.test(classifier[0])) return word + "の前の数字が階を表します。";
    return word + "はここで数の単位を示します。数字とひとまとまりで覚えましょう。";
  }

  const permission = /(?:[てで](?:も)?(?:いい|良い|よい|よろしい|大丈夫)(?:ですか|でしょうか|かな|ですかね|\?)|[てで]も構いませんか|させて(?:いただけ|もらえ)ますか)\??$/u;
  const request = /(?:[てで](?:ください(?:ませんか|ますか|ね)?|下さい|(?:もらえ|いただけ|頂け)(?:ますか|ませんか|るでしょうか|ますでしょうか|るかな)|くれ(?:ますか|ませんか|るかな)|ほしいです|欲しいです|もらってもいいですか)|お願い(?:できますか|できませんか)|[てで](?:くれる|もらえる|くれない|もらえない|いただける)\?)\??$/u;
  const order = /(?:をください|を下さい|をいただけますか|をもらえますか|(?:を|で|に|つ|枚|杯|分|人|個|本|,)?お願いします|をお願いしたいです)\??$/u;
  const invitation = /(?:ましょう(?:か)?|しよう(?:か|よ)?|行こう(?:か|よ)?|ませんか|どうですか|どうでしょうか|どうかな|ない\?|しないか|にしようよ)\??$/u;
  const permissionForms = [
    [
      [/^(may i) [a-z]/u, "は、自分が何かをしてよいか丁寧に尋ねる形です。後ろには動詞の原形が続きます。"],
      [/^(can i|could i) [a-z]/u, "を使って、自分がすることの許可を相手に求められます。行動するのは話し手です。"],
      [/^(is it (?:ok|okay|all right|alright) if i|would it be (?:ok|okay|all right|alright) if i) /u, "の後に自分がしたいことを置き、相手の了解を求めます。"],
      [/^(would you mind if i|do you mind if i) /u, "は、自分がそうしたら相手が気にするかを尋ねる形です。返事の肯定・否定に注意しましょう。"],
      [/^(am i allowed to) /u, "は、してよいかを規則や許可の面から確認する聞き方です。"]
    ],
    [
      [/^(?:我|[请請][问問],?我?)?(可以|能不能|可不可以|能)(?![你您])[一-鿿]/u, "を動作の前に置いて、してよいか相手に確認できます。"],
      [/(可以[吗嗎]|行[吗嗎])\??$/u, "をしたいことの後に添えると、「〜してもいいですか」と確認できます。"]
    ]
  ];
  const requestForms = [
    [
      [/^(could you|would you) (?!like\b|mind\b|be\b|have been\b)[a-z]+/u, "に動詞の原形を続けると、相手に何かを丁寧に頼めます。"],
      [/^(can you) (?!be\b)[a-z]+/u, "の後にしてほしいことを続ける、会話でよく使う頼み方です。"],
      [/^(would you mind|do you mind) [a-z]+ing\b/u, "の後に動詞の -ing 形を続け、相手に控えめに頼みます。"],
      [/^(please) [a-z]+/u, "を動詞の前に添えて相手に頼んでいます。語調によっては指示にも聞こえます。"],
      [/(please)\??$/u, "を最後に添えた頼み方です。何を頼みたいかを先に伝えます。"],
      [/^(could i ask you to|can i ask you to) /u, "の後に、相手にお願いしたい動作を続けます。"]
    ],
    [
      [/^(?:[请請][问問],?)?(麻[烦煩][你您]?|能不能|可不可以|可以|能)(?:[帮幫]我|[替给給]我)/u, "から切り出し、自分のためにしてほしいことを頼めます。"],
      [/^(麻[烦煩][你您]?)[一-鿿,]/u, "は、頼みごとの前に添える「お手数ですが」に近いひと言です。"],
      [/^([请請][你您]?)(?![问問])[一-鿿]/u, "をしてほしい動作の前に置いて、相手に依頼します。"],
      [/^(?:[你您])?(能不能|可不可以|方不方便)[一-鿿]/u, "は肯定と否定を並べた疑問の形です。相手が応じられるかを尋ねられます。"],
      [/^(?:[你您])?(可以|能)[一-鿿]+[吗嗎]\??$/u, "の後にしてほしい動作を置き、文末を疑問の形にして頼んでいます。"],
      [/^([帮幫]我)[一-鿿]/u, "の後に、手を貸してほしい動作を続けます。"],
      [/(一下)(?:[吗嗎吧])?\??$/u, "を動詞の後に添えて、頼み方を少しやわらげられます。必ずしも時間の指定ではありません。"]
    ]
  ];
  const orderForms = [
    [
      [/^(can i (?:get|have)|could i (?:get|have)|may i have|i'd like|i would like) /u, "の後に欲しいものを続けて、注文や希望を伝えられます。"],
      [/^(please) (?:give|bring|show|make|put|leave|send|take|pack|let|use|wrap|keep|save|hold)\b/u, "で始め、してほしいことを動詞で続ける頼み方です。"],
      [/\b(please)\??$/u, "は品物や希望を先に言い、最後に添えることもできます。"]
    ],
    [
      [/^([请請][给給]我|麻[烦煩][给給]我|我要|我想要|[给給]我|[来來]一)/u, "の後に欲しいものを続けて、注文や希望を伝えます。"],
      [/^([请請]|麻[烦煩])(?![问問])[一-鿿]/u, "を先に言ってから、相手にしてほしいことを続けられます。"],
      [/(就好|就行|就可以了)\??$/u, "は希望を述べた後で「それで十分です」と伝える言い方です。"]
    ]
  ];
  const invitationForms = [
    [
      [/^(would you like to|do you want to|want to|wanna) /u, "の後に動詞を続けて、相手の希望を聞きながら誘えます。"],
      [/^(how about|what about) /u, "の後に名詞や動詞の -ing 形を続けると、候補を出して相手の意向を聞けます。"],
      [/^(shall we|why don't we|let's) /u, "に動詞の原形を続けて、一緒にすることを提案できます。"]
    ],
    [
      [/(要不要|想不想)[一-鿿]/u, "は肯定形と否定形を並べて希望を尋ねる形です。ここでの否定は断りではありません。"],
      [/(一起|一同)[一-鿿].*(?:吧|[吗嗎]|怎[么麼][样樣])\??$/u, "を動作の前に置いて、「一緒に」と誘うことができます。"],
      [/(怎[么麼][样樣]|好[吗嗎])\??$/u, "を提案の後ろに添えて、相手の意向を尋ねます。"],
      [/(吧)\??$/u, "を語尾に添えて、一緒にすることを提案できます。"]
    ]
  ];

  function quoteHint(text, rules, english) {
    for (const [pattern, advice] of rules) {
      const found = pattern.exec(text);
      if (!found) continue;
      const marker = english ? found[1].replace(/\bi\b/gu, "I") : found[1];
      const label = english && text.startsWith(found[1]) ? marker.charAt(0).toUpperCase() + marker.slice(1) : marker;
      return "「" + label + "」" + advice;
    }
    return "";
  }

  const fragments = [
    [/何時|なんじ/u, /(what time)\b/u, /([几幾][点點])/u, "は、具体的な時刻を知りたいときの疑問表現です。"],
    [/どのくらい|どれくらい|何分|何時間/u, /\b(how long)\b/u, /(多久|多[长長][时時][间間])/u, "は、かかる時間や続く長さを尋ねる言い方です。"],
    [/どのくらい|どれくらい|どれほど|何キロ/u, /\b(how far)\b/u, /(多[远遠])/u, "は距離の目安を尋ねるときに使います。"],
    [/いくら|おいくら|何円/u, /\b(how much)\b/u, /(多少[钱錢]|[几幾][块塊])/u, "で値段を尋ねられます。品物を指して聞くときにも使えます。"],
    [/何[人名個枚台冊本回杯泊階]|いくつ/u, /\b(how many)\b/u, /([几幾]|多少)(?=[个個人位本杯张張次晚层層楼樓])/u, "は数を尋ねる表現です。後ろに何を数えるかを続けます。"],
    [/どうやって|どうすれ|どう行|行き方|どのように|にはどう/u, /\b(how (?:do|can|should) i)\b/u, /(怎[么麼]|如何)/u, "で方法を尋ねます。行き方や手順を聞くときにも使えます。"],
    [/どこ|どちら|場所/u, /\b(where)\b/u, /(在哪[里裡裏儿兒]?|哪[里裡裏儿兒])/u, "は場所を尋ねる言葉です。目的地なのか、今ある場所なのかは動詞と一緒に確認します。"],
    [/いつ|何日|何曜日/u, /\b(when|what day)\b/u, /(什[么麼][时時]候|哪天|星期[几幾])/u, "を使って、いつのことかを相手に尋ねられます。"],
    [/どの|どれ|どっち|どちら|何番/u, /\b(which)\b/u, /(哪)(?=[个個条條班一辆輛边邊本])/u, "は、候補の中からどれかを尋ねる言葉です。"],
    [/どうして|なぜ|なんで/u, /\b(why)\b/u, /([为為]什[么麼])/u, "は理由を尋ねる言葉です。言い方によっては相手を問い詰めるようにも聞こえます。"],
    [/誰|だれ/u, /\b(who)\b/u, /([谁誰])/u, "は人を尋ねる疑問詞です。人の名前が入るところに注目しましょう。"],
    [/何を|何が|何ですか|なんですか|どういう意味|何て|なんて/u, /\b(what)\b/u, /(什[么麼])/u, "で、知りたいものや内容を尋ねています。"],
    [/ありますか|いますか|ある\?|いる\?|空いて/u, /^(is there|are there|do you have)\b/u, /(有[没沒]有|有)(?=.+[吗嗎]|[一-鿿])/u, "を使って、探しているものがあるか確認できます。"],
    [/です(?:よ)?ね|ます(?:よ)?ね|合って|でいいんだ|だよね/u, /,(right)\??$/u, /([对對][吗嗎吧]|是[吗嗎吧])\??$/u, "を語尾に添えて、自分の理解が合っているか相手に確認できます。"],
    [/できる|できますか|可能ですか|ても大丈夫|使えますか/u, /^(can i|can we|is it possible to)\b/u, /(可以|能不能|能)/u, "を使って、したいことが可能かどうか確認できます。"],
    [/したらいい|すればいい|すべき|ほうがいい|方がいい/u, /\b(should i|should we)\b/u, /([应應][该該])/u, "を使って、どうするのがよいか相手の考えを聞けます。"],
    [/必要|しないといけ/u, /\b(need to|have to)\b/u, /(需要|必[须須])/u, "の後に、する必要がある動作を続けます。"],
    [/探して|さがして/u, /\b(looking for)\b/u, /(在找|正在找)/u, "の後に探しているものを置けます。"],
    [/たいです|たいん|たいな|たい$|たくて/u, /\b(i'd like to|i would like to|i want to)\b/u, /(我想|想要)/u, "の後にしたいことを置きます。希望を伝える表現で、決定とは限りません。"],
    [/予定|つもり|しようと思/u, /\b(plan to|planning to|going to)\b/u, /(打算|[计計][划劃])/u, "に続けて、これからする予定の動作を伝えられます。"],
    [/かも(?:しれ|知れ)|かも$|たぶん|多分/u, /\b(might|maybe|probably|may)\b/u, /(可能|也[许許]|大概)/u, "を使うと、断定せずに可能性を伝えられます。"],
    [/たことが|たことある/u, /\b(have you ever)\b/u, /([过過])(?:[吗嗎]|[一-鿿])/u, "は、以前に経験があるかを尋ねるときに使えます。"],
    [/てくれてありがとう|ていただきありがとう|助かりました/u, /^(thanks for|thank you for)\b/u, /([谢謝]{2}[你您]|感[谢謝][你您])/u, "に続けて、何に感謝しているかを具体的に伝えられます。"],
    [/たばかり|今さっき|ちょうど/u, /\b(just)\b/u, /([刚剛]{1,2})/u, "は、何かをしたばかりだと伝えるときに使えます。"],
    [/まだ.+(?:ている|てる|ています)/u, /\b(still)\b/u, /([还還]在)/u, "は、動作や状態がまだ続いていることを表せます。"],
    [/もし|たら|なら|れば/u, /\b(if)\b/u, /(如果|要是)/u, "の後に条件を置き、「もし〜なら」と話を切り出せます。"],
    [/ので|だから|から,/u, /\b(because)\b/u, /(因[为為])/u, "に続けて理由を説明できます。"],
    [/前に|する前/u, /\b(before)\b/u, /(之前|以前)/u, "は二つの出来事の前後関係を示します。どちらが先かを意識しましょう。"],
    [/後で|あとで|たら|てから/u, /\b(after|once)\b/u, /(之[后後]|以[后後])/u, "を使って、あることが済んだ後の動作を伝えられます。"],
    [/から.+(?:まで|へ|に)/u, /\b(from)\b.*\bto\b/u, /([从從]).+到/u, "の後が出発点です。行き先や終点と区別して聞き取ります。"],
    [/近く|近所|この辺|辺り|あたり/u, /\b(nearby|near|around here)\b/u, /(附近)/u, "は正確な位置ではなく、近くの範囲を示すときに使えます。"],
    [/隣|となり|向かい|向い/u, /\b(next to|across from|opposite)\b/u, /(旁[边邊]|[对對]面)/u, "は、目印になる場所との位置関係を伝える表現です。"],
    [/曲が|右折|左折/u, /\b(turn (?:left|right))\b/u, /((?:往|向)?[左右][拐转轉])/u, "で曲がる方向を伝えられます。曲がる地点は別に示します。"],
    [/まっすぐ|真っ直ぐ|直進/u, /\b(straight ahead|go straight|walk straight)\b/u, /(一直走|直走)/u, "は、道順を説明するときにまっすぐ進むことを示します。"],
    [/毎朝|毎晩|毎日|毎週|毎月/u, /\b(every) (?:morning|night|day|week|month)\b/u, /(每)(?=[天周週月晚])/u, "は、どのくらいの間隔で繰り返すかを示す言葉の前に置きます。"]
  ];

  function localHint(phrase, index, translation) {
    const english = index === 0;
    const text = english ? translation.replace(/([ap])\.m\.?/gu, "$1m ").trim() : translation;
    if (!usableText(phrase, index, text) || !consistent(phrase, text, english)) return none;
    const measured = measure(phrase, text, english);
    if (measured === false) return none;
    const body = text.replace(/^(?:excuse me,|[请請][问問],?|不好意思,)/u, "");
    let forms;
    if (permission.test(phrase)) forms = permissionForms;
    else if (order.test(phrase)) forms = orderForms;
    else if (request.test(phrase)) forms = requestForms;
    else if (invitation.test(phrase)) forms = invitationForms;
    if (forms) {
      if (forms === permissionForms && /^[你您]/u.test(body)) return none;
      if (forms === requestForms && /^(?:(?:can|may|could|should) i\b|我(?:想|能|可以))/u.test(body)) return none;
      if (/^(?:[请請]你|[请請]您|可以|能不能|要不要|可不可以|[请請][问問])(?:[吗嗎])?\??$/u.test(body)) return none;
      const usage = quoteHint(body, forms[english ? 0 : 1], english);
      if (usage) return describe(index, usage);
      if (forms !== invitationForms || /ませんか|ない\?/u.test(phrase)) return none;
    }
    if (measured) return describe(index, measured);
    for (const [original, englishForm, chineseForm, advice] of fragments) {
      if (!original.test(phrase)) continue;
      const usage = quoteHint(body, [[english ? englishForm : chineseForm, advice]], english);
      if (usage) return describe(index, usage);
    }
    if (/(?:ですか|ますか|なの|てる|たの|るの|かな|だっけ)\??$/u.test(phrase) &&
        !/いつ|何|ど[こちれう]|なぜ|だれ|誰|いくら|いくつ/u.test(phrase)) {
      const usage = quoteHint(body, english ? [
        [/^(do you|does (?:it|this|the)|did you) [a-z]/u, "で始める疑問文では、動作を表す動詞は原形にします。"],
        [/^(is (?:it|this|the)|are you|are (?:these|they)) [a-z]/u, "では主語の前に be 動詞を出して、相手に確認しています。"]
      ] : [[/([吗嗎])\??$/u, "を文末に付けると、はい・いいえで答えられる質問にできます。"]], english);
      if (usage) return describe(index, usage);
    }
    return none;
  }

  function explain(source, language, target) {
    const index = languages.indexOf(language);
    if (index < 0 || typeof source !== "string" || typeof target !== "string" ||
        source.length > 256 || target.length > 512 || /[\u0000-\u001f\u007f]/u.test(source + target)) return none;
    const original = normalize(source);
    const compact = original.replace(/[\s,]/gu, "");
    const phrase = /^お?箸を?もう[一1]膳(?:いただけますか|もらえますか|お願いします|ください)\??$/u.test(compact)
      ? "お箸をもう一膳いただけますか?" : original;
    const translation = normalize(target);
    const registered = lessons.get(phrase) ?? lessons.get(compact);
    if (registered) {
      for (const lesson of registered) {
        if (lesson.targets[index].has(translation)) return describe(index, lesson.usage, lesson.reply);
      }
      return none;
    }
    return meeting(phrase, index, translation) || localHint(phrase, index, translation);
  }

  return Object.freeze({ explain, examples });
})()
