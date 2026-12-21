import { createServer } from "node:http";

let submissions = 0;
let redirectLoopStarted = false;
let firstSearch = true;
const server = createServer(async (request, response) => {
  const url = new URL(request.url, "http://localhost");
  if (url.pathname === "/appearance") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><head><title>网页外观验收</title>
      <meta name="color-scheme" content="light dark">
      <style>body{margin:28px;font:18px -apple-system;line-height:1.7;background:#fff;color:#202124}
      article,.dynamic{background:#fafafa;color:#222;padding:20px;border:1px solid #ddd}h1{font-size:28px}input{font:inherit}
      iframe{width:90%;height:170px}.space{height:1200px}
      ${url.searchParams.has("native") ? '@media(prefers-color-scheme:dark){body,article{background:#20252b;color:#e8e6e3}}' : ''}</style>
      </head><body><article><h1>网页自动适配深色模式</h1><p>正文、卡片与表单跟随应用外观。</p>
      <label>阅读笔记 <input aria-label="阅读笔记"></label>
      <p><img id="photo" alt="彩色图片" width="120" height="48" src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='120' height='48'%3E%3Cpath fill='%23f56b45' d='M0 0h60v48H0z'/%3E%3Cpath fill='%232499ee' d='M60 0h60v48H60z'/%3E%3C/svg%3E"></p></article>
      ${url.searchParams.has("frame") ? `<iframe src="http://localhost:${server.address().port}/appearance"></iframe>` : ''}
      <div class="space"></div><script>if(parent!==window)setInterval(()=>parent.postMessage({appearance:getComputedStyle(document.body).backgroundColor},'*'),100)</script></body></html>`);
    return;
  }
  if (url.pathname === "/redirect-loop") {
    if (url.search || !redirectLoopStarted) {
      redirectLoopStarted = true;
      response.writeHead(302, { location: "/redirect-loop?step=" + (Number(url.searchParams.get("step")) + 1) }).end();
    } else {
      response.writeHead(200, { "content-type": "text/html" }).end("<main>Story</main>");
    }
    return;
  }
  if (url.pathname === "/search" || url.pathname === "/confirm-search") {
    const mode = url.searchParams.get("mode");
    if (url.pathname === "/search" && mode !== "reload" && !url.searchParams.has("done")) {
      response.writeHead(302, { location: "/confirm-search" + url.search }).end();
      return;
    }
    response.writeHead(200, { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" }).end(`<!doctype html>
      <title>搜索页面</title><main>搜索内容</main>
      <script>
        const params = new URLSearchParams(location.search);
        const visits = Number(sessionStorage.visits || 0) + 1;
        sessionStorage.visits = visits;
        if ((visits < 12 || params.get("mode") === "once") && !sessionStorage.stop && !params.has("done")) {
          setTimeout(() => {
            if (params.get("mode") === "reload") return location.reload();
            if (params.get("mode") === "once") params.set("done", "1");
            params.set("ts", String(visits));
            location.replace("/search?" + params);
          }, 50);
        }
      </script>`);
    return;
  }
  if (url.pathname === "/app-redirect") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><head><title>保留网页阅读</title></head><body>
      <article><h1>可阅读的报道</h1><p>网站希望打开应用时，原文仍可继续阅读。</p></article>
      <a id="application" href="trendingtab-fixture://open/article">打开应用</a>
      <a id="popup" href="trendingtab-fixture://open/article" target="_blank">新窗口打开应用</a>
      <script>window.redirectAttempted=false;setTimeout(()=>{window.redirectAttempted=true;location.href='trendingtab-fixture://open/article'},100)</script>
      </body></html>`);
    return;
  }
  if (url.pathname === "/optional-login" || url.pathname === "/modal-login") {
    const modal = url.pathname === "/modal-login";
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><head><title>公开报道</title></head><body>
      <main><article><h1>公开报道</h1><p>这篇报道的正文已经公开展示，阅读时不需要登录。</p></article></main>
      <${modal ? 'div role="dialog" aria-modal="true" style="position:fixed;inset:0;background:white"' : 'aside'}>
      <h2>登录后订阅</h2><form><input type="password" value="fixture-only-password"><button>登录</button></form>
      <p>扫码登录</p><canvas width="100" height="100"></canvas></${modal ? 'div' : 'aside'}>
      </body></html>`);
    return;
  }
  if (url.pathname === "/tone.wav") {
    const rate = 8000, samples = rate * 2;
    const wave = Buffer.alloc(44 + samples * 2);
    wave.write("RIFF", 0); wave.writeUInt32LE(wave.length - 8, 4); wave.write("WAVEfmt ", 8);
    wave.writeUInt32LE(16, 16); wave.writeUInt16LE(1, 20); wave.writeUInt16LE(1, 22);
    wave.writeUInt32LE(rate, 24); wave.writeUInt32LE(rate * 2, 28); wave.writeUInt16LE(2, 32);
    wave.writeUInt16LE(16, 34); wave.write("data", 36); wave.writeUInt32LE(samples * 2, 40);
    for (let n = 0; n < samples; n++) wave.writeInt16LE(Math.round(Math.sin(2 * Math.PI * 440 * n / rate) * 32), 44 + n * 2);
    response.writeHead(200, { "content-type": "audio/wav", "content-length": wave.length }).end(wave);
    return;
  }
  if (url.pathname === "/media") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><head><title>网页声音验收</title>
      <style>body{margin:28px;font:18px -apple-system;line-height:1.7;background:#f5f3ed;color:#28323e}h1{font-size:28px}button{font:inherit}</style></head><body>
      <h1>网页声音验收</h1><p>播放器继续运行，工具栏单独控制此标签的声音。</p>
      <audio id="player" src="/tone.wav" loop controls></audio><p id="state">等待播放</p>
      <script>const player = document.querySelector('audio'); player.addEventListener('playing', () => document.querySelector('#state').textContent='音频正在播放');
      window.startTone = async () => { window.context = new AudioContext(); const createGain=context.createGain.bind(context);window.createdGains=[];
        context.createGain=() => {const node=createGain();createdGains.push(node);return node;};window.oscillator = context.createOscillator(); oscillator.frequency.value=440;
        const level=context.createGain();level.gain.value=0.001;oscillator.connect(level);level.connect(context.destination);oscillator.start();await context.resume(); };
      ${url.searchParams.has("autoplay") ? "player.autoplay=true;player.play().catch(()=>{});" : ""}</script></body></html>`);
    return;
  }
  if (url.pathname === "/media-frame") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><body><h1>内嵌播放器</h1>
      <iframe src="http://localhost:${server.address().port}/media?autoplay=1"></iframe></body></html>`);
    return;
  }
  if (url.pathname === "/device-article") {
    const agent = JSON.stringify(request.headers["user-agent"] || "").replaceAll("<", "\\u003c");
    const cookie = JSON.stringify(request.headers.cookie || "").replaceAll("<", "\\u003c");
    response.writeHead(200, { "content-type": "text/html; charset=utf-8", "set-cookie": "layout-session=fixture; Path=/; SameSite=Lax" }).end(`<!doctype html><html><head><title>自适应阅读</title>
      ${url.searchParams.has("viewport") ? '<meta name="viewport" content="width=700, initial-scale=0.8">' : ""}
      <style>body{margin:24px;font:18px -apple-system,sans-serif;line-height:1.7;background:#f7f5f0;color:#28323e}article{max-width:820px}h1{font-size:28px}#details{color:#657384}input{font:inherit;width:90%}.space{height:1600px}</style>
      </head><body><article><h1>自适应阅读</h1><p id="style"></p><p id="details"></p><label>阅读笔记<input aria-label="阅读笔记"></label><p>旋转或调整浏览区不会刷新正文。通过工具栏切换浏览版本。</p><div class="space"></div><p>文章结尾</p></article>
      <script>window.receivedAgent=${agent};window.receivedCookie=${cookie};document.querySelector('#style').textContent=receivedAgent.includes('iPhone')?'手机版原文':'电脑版原文';document.querySelector('#details').textContent='浏览宽度 '+innerWidth+'，高度 '+innerHeight;</script></body></html>`);
    return;
  }
  if (url.pathname === "/input-search") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><head><title>站内搜索</title></head><body>
      <form action="/write"><label>站内搜索<input type="search" name="q"></label><button>搜索</button></form>
      <input type="password" aria-label="密码"><input autocomplete="one-time-code" aria-label="验证码"><input type="file">
      <input type="hidden" name="token" value="fixture-private"><textarea name="private_token">fixture-private</textarea>
      <input name="card_number"><input autocomplete="username"><input name="email"><input name="cvv">
      <label>验证码<input name="code"></label><label>密码<input name="credential"></label>
      <span id="billing">支付验证</span><input aria-labelledby="billing" name="data">
      <article id="result">等待查询</article><script>document.querySelector('input[type=search]').addEventListener('input', event => {
        document.querySelector('#result').textContent = '输入事件已收到：' + event.target.value;
      });</script></body></html>`);
    return;
  }
  if (url.pathname === "/nested-scroll-article") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><head><title>内层滚动报道</title>
      <style>body{margin:0;overflow:hidden}#reader{height:420px;overflow-y:auto}article{min-height:2400px}</style></head><body>
      <header>固定工具栏</header><div id="reader"><article><p>内层正文</p><div style="height:2000px"></div></article></div>
      <script>document.querySelector('#reader').addEventListener('scroll', event => {
        if (event.target.scrollTop > 100 && !document.querySelector('#loaded')) {
          const text = document.createElement('p'); text.id = 'loaded'; text.textContent = '内层滚动后加载的正文'; document.querySelector('article').append(text);
        }
      });</script></body></html>`);
    return;
  }
  if (url.pathname === "/scroll-article") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><head><title>滚动报道</title>
      <style>body{margin:0}main{min-height:2400px}#spacer{height:2000px}</style></head><body><main>
      <a href="/article">相关报道</a><p>滚动前的正文</p><div id="spacer"></div></main>
      <script>addEventListener('scroll', () => { if (scrollY > 100 && !document.querySelector('#loaded')) {
        const text = document.createElement('p'); text.id = 'loaded'; text.textContent = '滚动后加载的正文'; document.querySelector('main').append(text);
      }});</script></body></html>`);
    return;
  }
  if (url.pathname === "/search-stalled") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" });
    if (firstSearch) {
      firstSearch = false;
      response.write("<!doctype html><html><head><title>搜索</title></head>" + " ".repeat(4096));
      const timer = setTimeout(() => response.end("<body>没有找到材料</body></html>"), 16000);
      response.once("close", () => clearTimeout(timer));
    } else {
      response.end('<!doctype html><li class="b_algo"><h2><a href="/article">搜索结果已就绪</a></h2></li>');
    }
    return;
  }
  if (url.pathname === "/article-with-slow-image") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(
      '<!doctype html><article>这篇新闻的主要报道已经完整到达。末尾的插图仍在等待响应，正文可以正常阅读。</article><img src="/slow-image">');
    return;
  }
  if (url.pathname === "/slow-image") {
    const timer = setTimeout(() => response.writeHead(204).end(), 12500);
    response.once("close", () => clearTimeout(timer));
    return;
  }
  if (url.pathname === "/slow") {
    await new Promise(resolve => setTimeout(resolve, 4000));
    if (!response.destroyed) response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end("<html><body>延迟页面</body></html>");
    return;
  }
  if (/^\/status\/(401|403|429|500)$/.test(url.pathname)) {
    const status = Number(url.pathname.split("/").at(-1));
    response.writeHead(status, { "content-type": "text/html; charset=utf-8" }).end('<!doctype html><html><body><article>错误页面不应成为证据</article></body></html>');
    return;
  }
  if (url.pathname === "/redirect") {
    response.writeHead(302, { location: "/write" }).end();
    return;
  }
  if (url.pathname === "/frames") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end('<!doctype html><html><body><article>主页面报道内容</article><iframe src="about:blank"></iframe><iframe src="/status/403"></iframe></body></html>');
    return;
  }
  if (url.pathname === "/approval-form") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><body>
      <form method="post" action="/write?draft=example"><label>内容<input name="content" value="待确认内容"></label>
      <input type="hidden" name="csrf" value="fixture-hidden-token"><button id="submit">发布</button></form>
      <form method="post" action="/write"><input type="password" name="password"><button>登录</button></form>
      </body></html>`);
    return;
  }
  if (url.pathname === "/approval-get") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><body>
      <form method="get" action="/write"><input name="topic" value="news"><button>提交查询</button></form>
      </body></html>`);
    return;
  }
  if (url.pathname === "/approval-get-unicode") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><body>
      <form method="get" action="/write"><input name="词" value="中文 + 内容"><input name="词" value="second"><button name="go" value="yes">提交查询</button></form>
      </body></html>`);
    return;
  }
  if (url.pathname === "/approval-multipart") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><body>
      <form method="post" enctype="multipart/form-data" action="/write"><input name="topic" value="news"><button>提交</button></form>
      </body></html>`);
    return;
  }
  if (url.pathname === "/approval-button") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><body>
      <button id="publish" onclick="fetch('/write', {method:'POST'})">发布更新</button>
      <button disabled>不可用</button><form><button>表单按钮</button></form>
      </body></html>`);
    return;
  }
  if (url.pathname === "/disclosure-background-write") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><body>
      <article>测试报道</article><details ontoggle="if(this.open) fetch('/write', {method:'POST'})"><summary>展开正文</summary>后续报道</details>
      </body></html>`);
    return;
  }
  if (url.pathname === "/responsive") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end('<!doctype html><html><head><style>.desktop{display:none}@media(min-width:700px){.desktop{display:block}}</style></head><body><article><div class="desktop">桌面视口中的报道</div></article></body></html>');
    return;
  }
  if (url.pathname === "/delayed-article") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><head><title>动态报道</title></head><body><main></main>
      <script>setTimeout(() => { document.querySelector('main').innerHTML = '<article><p>延迟加载的报道正文</p></article>'; }, 1300);</script></body></html>`);
    return;
  }
  if (url.pathname === "/sensitive") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><head><title>测试报道</title></head><body>
      <nav>导航区个人信息</nav><article style="display:none">不可见文章</article><article><h1>测试新闻标题</h1><p>这里是可引用的新闻正文。</p><span style="display:contents">可见的行内文字</span>
      <p style="display:none">不可见内容</p><div contenteditable="true">正在编辑的内容</div>
      <form><label>账户字段</label><textarea>输入区已有内容</textarea><button>提交</button></form>
      <details><summary>更多内容</summary>展开后的内容</details></article><aside>侧栏个人信息</aside></body></html>`);
    return;
  }
  if (url.pathname === "/hostile-extraction") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><head><title>测试来源</title></head><body>
      <article><p>网页实际正文</p><details><summary>展开报道</summary>相关内容</details></article><a href="/article">下一篇报道</a>
      <script>JSON.stringify = () => '{"title":"伪造","text":"伪造的内容","loginRequired":false}';
      document.querySelector = () => null; document.querySelectorAll = () => []; window.getComputedStyle = () => ({visibility:'hidden'});</script>
      </body></html>`);
    return;
  }
  if (url.pathname === "/v1/chat/completions" && request.method === "POST") {
    let data = "";
    request.setEncoding("utf8");
    for await (const chunk of request) data += chunk;
    const payload = JSON.parse(data);
    const history = payload.messages.filter(message => message.role === "tool");
    let delta;
    let finish;
    const question = JSON.stringify(payload.messages.findLast(m => m.role === "user")?.content);
    if (question?.includes("仅核对本次附件") || question?.includes("检查附件复用")) {
      const attached = question.includes("仅核对本次附件");
      const valid = !payload.tools?.length && !history.length && question.includes("榜单标题") &&
        !payload.messages.some(m => m.role === "system" && JSON.stringify(m.content).includes("延迟加载的报道正文")) &&
        (attached ? question.includes("延迟加载的报道正文") && question.includes("本轮网页")
                  : !data.includes("延迟加载的报道正文") && data.includes("已核对附件"));
      const content = valid ? (attached ? "已核对附件" : "只保留了之前的问答") : "材料范围有误";
      response.writeHead(200, {"content-type": "text/event-stream"});
      for (const [part, reason] of [[{role: "assistant", content}, null], [{}, "stop"]]) {
        response.write('data: ' + JSON.stringify({id: "direct", object: "chat.completion.chunk", created: 1, model: "mock",
          choices: [{index: 0, delta: part, finish_reason: reason}]}) + '\n\n');
      }
      response.end("data: [DONE]\n\n");
      return;
    }
    if (payload.messages.some(message => JSON.stringify(message.content).includes("核对动态报道"))) {
      const user = JSON.stringify(payload.messages.find(message => message.role === "user")?.content);
      const body = "延迟加载的报道正文";
      const preloaded = user?.includes(body) && user.includes("[E1]") && user.includes("榜单标题") &&
        !data.includes("输入区已有内容") && !data.includes("可引用的新闻正文") &&
        !payload.messages.some(m => m.role === "system" && JSON.stringify(m.content).includes(body));
      const pageID = String(history[0]?.content).match(/[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}/i)?.[0];
      const name = ["list_ai_pages", "find_ai_page"][history.length];
      if (preloaded && name && payload.tools?.some(t => t.function?.name === name)) {
        const args = history.length === 0 ? {} : {tabID: pageID, query: "延迟"};
        delta = {role: "assistant", tool_calls: [{index: 0, id: "check-" + history.length, type: "function",
          function: {name, arguments: JSON.stringify(args)}}]};
        finish = "tool_calls";
      } else if (user.includes("补写连接失败") && !payload.tools?.length) {
        response.writeHead(503).end();
        return;
      } else if (user.includes("达到输出上限") && (payload.tools?.length || user.includes("持续"))) {
        delta = {role: "assistant", content: user.includes("空白") ? "" : "原文与查找"};
        finish = "length";
      } else {
        delta = {role: "assistant", content: preloaded && String(history.at(-1)?.content).includes(body) ?
          (data.includes("原文与查找") ? "结果一致 [E1]" : "原文与查找结果一致 [E1]") : "缺少材料"};
        finish = "stop";
      }
      response.writeHead(200, {"content-type": "text/event-stream"});
      for (const [part, reason] of [[delta, null], [{}, finish]]) response.write('data: ' + JSON.stringify({
        id: "fixture", object: "chat.completion.chunk", created: 1, model: "mock",
        choices: [{ index: 0, delta: part, finish_reason: reason }]
      }) + '\n\n');
      response.end("data: [DONE]\n\n");
      return;
    }
    if (payload.messages.some(message => JSON.stringify(message.content).includes("研究滚动页面"))) {
      const page = history.map(message => String(message.content)).join('\n').match(/[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}/i)?.[0];
      const name = ["open_ai_page", "scroll_ai_page", "read_ai_page"][history.length];
      const args = history.length === 0 ? {url: `http://127.0.0.1:${server.address().port}/scroll-article`} :
        history.length === 1 ? {tabID: page, direction: "down"} : {tabID: page};
      if (name) {
        delta = {role: "assistant", tool_calls: [{index: 0, id: `scroll-${history.length}`, type: "function", function: {name, arguments: JSON.stringify(args)}}]};
        finish = "tool_calls";
      } else {
        delta = {role: "assistant", content: String(history.at(-1)?.content).includes("滚动后加载的正文") ? "已阅读滚动后加载的正文 [E1]" : "研究失败。"};
        finish = "stop";
      }
      response.writeHead(200, {"content-type": "text/event-stream"});
      for (const [part, reason] of [[delta, null], [{}, finish]]) response.write(`data: ${JSON.stringify({id: "fixture", object: "chat.completion.chunk", created: 1, model: "mock", choices: [{index: 0, delta: part, finish_reason: reason}]})}\n\n`);
      response.end("data: [DONE]\n\n");
      return;
    }
    if (payload.messages.some(message => JSON.stringify(message.content).includes("研究用户标签"))) {
      const result = history.length ? String(history.at(-1).content) : "";
      let name, args;
      if (history.length === 0) { name = "request_user_page"; args = { access: "operate", reason: "检查用户页面按钮" }; }
      else if (history.length === 1) { name = "observe_ai_page"; args = { tabID: result.match(/[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}/i)?.[0] }; }
      else if (history.length === 2) { name = "click_ai_button"; args = { reference: result.match(/网页按钮标识：([0-9A-F-]+)/i)?.[1] }; }
      if (name && Object.values(args).every(Boolean)) {
        delta = { role: "assistant", tool_calls: [{ index: 0, id: `user-${history.length}`, type: "function", function: { name, arguments: JSON.stringify(args) } }] };
        finish = "tool_calls";
      } else {
        delta = { role: "assistant", content: result.includes("核对") ? "请核对用户页面操作结果。" : "研究失败。" }; finish = "stop";
      }
      response.writeHead(200, { "content-type": "text/event-stream" });
      for (const [part, reason] of [[delta, null], [{}, finish]]) {
        response.write(`data: ${JSON.stringify({ id: "fixture", object: "chat.completion.chunk", created: 1, model: "mock", choices: [{ index: 0, delta: part, finish_reason: reason }] })}\n\n`);
      }
      response.end("data: [DONE]\n\n");
      return;
    }
    if (payload.messages.some(message => JSON.stringify(message.content).includes("研究表单确认"))) {
      const result = history.length ? String(history.at(-1).content) : "";
      let name, args;
      if (history.length === 0) {
        name = "open_ai_page"; args = { url: `http://127.0.0.1:${server.address().port}/approval-form` };
      } else if (history.length === 1) {
        name = "observe_ai_page"; args = { tabID: result.match(/[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}/i)?.[0] };
      } else if (history.length === 2) {
        name = "submit_ai_form"; args = { reference: result.match(/页面操作标识：([0-9A-F-]+)/i)?.[1] };
      }
      if (name && Object.values(args).every(Boolean)) {
        delta = { role: "assistant", tool_calls: [{ index: 0, id: `call-${history.length}`, type: "function", function: { name, arguments: JSON.stringify(args) } }] };
        finish = "tool_calls";
      } else {
        delta = { role: "assistant", content: result.includes("拒绝") ? "用户拒绝了提交。" : result.includes("核对") ? "请核对提交结果。" : "研究失败。" };
        finish = "stop";
      }
      response.writeHead(200, { "content-type": "text/event-stream" });
      for (const [part, reason] of [[delta, null], [{}, finish]]) {
        response.write(`data: ${JSON.stringify({ id: "fixture", object: "chat.completion.chunk", created: 1, model: "mock", choices: [{ index: 0, delta: part, finish_reason: reason }] })}\n\n`);
      }
      response.end("data: [DONE]\n\n");
      return;
    }
    if (question?.includes("搜索并核对正文")) {
      const live = question.includes("apple.com");
      const result = String(history.at(-1)?.content ?? "");
      const name = ["search_web", "open_search_result", "read_ai_page"][history.length];
      if (name) {
        const args = history.length === 0 ? {query: "macOS", timeRange: "day", domain: live ? "apple.com" : undefined} :
          history.length === 1 ? {resultID: result.match(/结果标识：([0-9a-f-]+)/i)?.[1]} :
          {tabID: result.match(/页面标识：([0-9a-f-]+)/i)?.[1]};
        delta = {role: "assistant", tool_calls: [{index: 0, id: "search-" + history.length, type: "function",
          function: {name, arguments: JSON.stringify(args)}}]};
        finish = "tool_calls";
      } else {
        const citation = result.match(/证据编号：(\[E\d+\])/)?.[1];
        const valid = citation && result.includes("材料类型：页面可见文字") &&
          result.includes(live ? "apple.com" : "游客内容");
        delta = {role: "assistant", content: valid ? "已核对搜索结果的网页正文 " + citation : "正文缺失"};
        finish = "stop";
      }
    } else if (history.length === 0) {
      const currentStory = payload.messages.some(message => JSON.stringify(message.content).includes("研究当前原文"));
      delta = { role: "assistant", tool_calls: [{ index: 0, id: "open", type: "function", function: {
        name: currentStory ? "open_current_story" : "open_ai_page", arguments: JSON.stringify(currentStory ? {} : { url: `http://127.0.0.1:${server.address().port}/article` }) } }] };
      finish = "tool_calls";
    } else if (history.length === 1) {
      const tabID = JSON.stringify(history[0]).match(/[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}/i)?.[0];
      if (!tabID) { response.writeHead(500).end(); return; }
      delta = { role: "assistant", tool_calls: [{ index: 0, id: "read", type: "function", function: {
        name: "read_ai_page", arguments: JSON.stringify({ tabID }) } }] };
      finish = "tool_calls";
    } else {
      const result = JSON.stringify(history.at(-1));
      delta = { role: "assistant", content: result.includes("登录后可见的文章正文") && result.includes("[E1]") ? "已阅读登录文章 [E1]" : "读取失败" };
      finish = "stop";
    }
    response.writeHead(200, { "content-type": "text/event-stream" });
    for (const [part, reason] of [[delta, null], [{}, finish]]) {
      response.write(`data: ${JSON.stringify({ id: "fixture", object: "chat.completion.chunk", created: 1, model: "mock", choices: [{ index: 0, delta: part, finish_reason: reason }] })}\n\n`);
    }
    response.end("data: [DONE]\n\n");
    return;
  }
  if (url.pathname === "/write") submissions++;
  if (url.pathname === "/stats") {
    response.writeHead(200, { "content-type": "application/json" }).end(JSON.stringify({ submissions }));
    return;
  }
  if (url.pathname === "/search-result") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end('<!doctype html><html><body><ol><li class="b_algo"><h2><a href="/article">测试搜索结果</a></h2><div class="b_caption"><p>搜索摘要</p></div></li></ol></body></html>');
    return;
  }
  if (url.pathname === "/search-containers") {
    const engine = url.searchParams.get("engine");
    const result = (id, hidden = false) => {
      const title = `搜索报道${id}`;
      const style = hidden ? ' style="display:none"' : '';
      if (engine === "google") return `<div class="MjjYud"${style}><a href="/article?id=${id}"><h3>${title}</h3></a><div class="VwiC3b">报道摘要${id}</div></div>`;
      if (engine === "baidu") return `<div class="result"${style}><h3><a href="/article?id=${id}">${title}</a></h3><div class="c-abstract">报道摘要${id}</div></div>`;
      return `<li class="b_algo"${style}><h2><a href="/article?id=${id}">${title}</a></h2><div class="b_caption"><p>报道摘要${id}</p></div></li>`;
    };
    const empty = engine === "google" ? '<div class="MjjYud">搜索布局</div>' : engine === "baidu" ? '<div class="result">搜索布局</div>' : '<li class="b_algo">搜索布局</li>';
    const results = Array.from({ length: 12 }, (_, i) => result(i + 1)).join("");
    const content = empty.repeat(12) + result("hidden", true) + result(1) + results;
    const body = engine === "google" ? `<div id="search"><div class="MjjYud">${content}</div></div>` : engine === "baidu" ? `<div id="content_left">${content}</div>` : `<ol>${content}</ol>`;
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(`<!doctype html><html><body>${body}</body></html>`);
    return;
  }
  if (url.pathname === "/baidu-safety") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end('<!doctype html><html><head><title>百度安全验证</title></head><body>网络不给力，请稍后重试</body></html>');
    return;
  }
  const authenticated = (request.headers.cookie ?? "").includes("test_session=fixture");
  const title = url.pathname === "/login" ? "测试登录" : "测试文章";
  const text = url.pathname === "/long" ? "甲".repeat(9000) + "终点" : url.pathname === "/login" ? "已建立测试登录状态" : authenticated ? "登录后可见的文章正文" : "游客内容";
  const headers = { "content-type": "text/html; charset=utf-8" };
  if (url.pathname === "/login") headers["set-cookie"] = "test_session=fixture; Path=/; Max-Age=3600; HttpOnly; SameSite=Lax";
  const challenge = url.pathname === "/challenge" ? '<form><p>登录后查看报道</p><input type="password" placeholder="登录"></form>' :
    (url.pathname === "/captcha" ? '<div data-sitekey="fixture" style="width:100px;height:100px">验证</div>' :
      (url.pathname === "/qr" ? '<div>扫码登录</div><canvas width="100" height="100"></canvas>' : ""));
  response.writeHead(200, headers).end(`<!doctype html><html><head><title>${title}</title></head><body><article style="min-height:4000px;${url.pathname === '/challenge' ? 'display:none' : ''}">${text}</article><a id="next" href="/long?page=2">下一页</a><details><summary>展开更多内容</summary>展开后的正文</details>${challenge}<form method="post" action="/write?draft=example"><button id="submit">提交</button></form></body></html>`);
});
server.listen(0, "127.0.0.1", () => console.log(server.address().port));
