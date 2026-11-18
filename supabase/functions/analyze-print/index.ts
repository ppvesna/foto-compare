import Anthropic, { toFile } from "npm:@anthropic-ai/sdk@0.133.0";

const SYSTEM_PROMPT = `Ты эксперт по контролю качества печати.
Тебе передают два изображения:
1. Цифровой оригинал (эталон)
2. Фотография распечатки этого файла

Твоя задача — проанализировать качество печати и найти отличия.
Оба изображения уже приложены к сообщению. Сравни их визуально. Не вызывай инструменты и не запрашивай подтверждение.
Отвечай ТОЛЬКО валидным JSON без markdown-блоков.`;

const USER_PROMPT =
  `Сравни эти два изображения. Первое — цифровой оригинал, второе — фото распечатки.

Верни JSON строго в таком формате:
{
  "verdict": "отлично" | "хорошо" | "удовлетворительно" | "плохо",
  "score": число от 0 до 100,
  "summary": "одно предложение — общий вывод",
  "issues": [
    {
      "type": "цвет" | "резкость" | "полосы" | "пятна" | "обрезка" | "яркость" | "другое",
      "severity": "низкая" | "средняя" | "высокая",
      "location": "где на изображении (например: правый нижний угол, центр, по всей площади)",
      "description": "что именно не так"
    }
  ],
  "recommendations": [
    "конкретный совет по улучшению"
  ]
}

Если печать качественная и проблем нет — issues должен быть пустым массивом.`;

class AgentFailure extends Error {
  constructor(readonly code: string, message: string, readonly status = 502) {
    super(message);
  }
}

const CORS_HEADERS = { "Access-Control-Allow-Origin": "*" };

const IMAGE_EXTENSIONS = {
  "image/jpeg": "jpg",
  "image/png": "png",
  "image/gif": "gif",
  "image/webp": "webp",
} as const;
type ImageMediaType = keyof typeof IMAGE_EXTENSIONS;

function decodeImage(data: unknown, mediaType: unknown, name: string) {
  const type = mediaType ?? "image/jpeg";
  if (
    typeof data !== "string" || !data ||
    typeof type !== "string" || !Object.hasOwn(IMAGE_EXTENSIONS, type)
  ) {
    throw new Error("Нужны два изображения JPEG, PNG, GIF или WebP");
  }
  const bytes = Uint8Array.from(atob(data), (char) => char.charCodeAt(0));
  return {
    bytes,
    type,
    filename: `${name}.${IMAGE_EXTENSIONS[type as ImageMediaType]}`,
  };
}

async function analyzeWithAgent(
  ref: ReturnType<typeof decodeImage>,
  cmp: ReturnType<typeof decodeImage>,
  requestSignal: AbortSignal,
): Promise<string> {
  const apiKey = Deno.env.get("ANTHROPIC_API_KEY");
  const agentId = Deno.env.get("AGENT_ID");
  const environmentId = Deno.env.get("ENV_ID");
  if (!apiKey || !agentId || !environmentId) {
    throw new AgentFailure(
      "agent_configuration",
      "AI-анализ не настроен на сервере",
    );
  }

  const client = new Anthropic({ apiKey, maxRetries: 0 });
  const controller = new AbortController();
  const deadline = AbortSignal.timeout(110_000);
  const options = {
    signal: AbortSignal.any([
      requestSignal,
      controller.signal,
      deadline,
    ]),
  };
  const fileIds: string[] = [];
  let sessionId: string | undefined;
  let step = "upload";

  try {
    for (const image of [ref, cmp]) {
      const uploaded = await client.beta.files.upload({
        file: await toFile(image.bytes, image.filename, { type: image.type }),
      }, options);
      fileIds.push(uploaded.id);
    }
    const [refId, cmpId] = fileIds;
    step = "session";
    const session = await client.beta.sessions.create({
      agent: agentId,
      environment_id: environmentId,
      resources: [
        { type: "file", file_id: refId, mount_path: `/${ref.filename}` },
        { type: "file", file_id: cmpId, mount_path: `/${cmp.filename}` },
      ],
    }, options);
    sessionId = session.id;

    step = "stream";
    const stream = await client.beta.sessions.events.stream(
      sessionId,
      {},
      options,
    );
    step = "send";
    await client.beta.sessions.events.send(sessionId, {
      events: [{
        type: "user.message",
        content: [
          { type: "image", source: { type: "file", file_id: refId } },
          { type: "image", source: { type: "file", file_id: cmpId } },
          {
            type: "text",
            text: `${SYSTEM_PROMPT}

Эталон: /mnt/session/uploads/${ref.filename}.
Фото оттиска: /mnt/session/uploads/${cmp.filename}.

${USER_PROMPT}`,
          },
        ],
      }],
    }, options);

    step = "response";
    let lastMessage = "";
    for await (const event of stream) {
      if (event.type === "agent.message") {
        const text = event.content
          .flatMap((block) => block.type === "text" ? [block.text] : [])
          .join("");
        if (text.trim()) lastMessage = text;
      }
      if (event.type === "session.error") {
        throw new AgentFailure(
          `agent_${event.error.type}`,
          "Агент сообщил об ошибке во время анализа",
        );
      }
      if (event.type === "session.status_idle") {
        const reason = event.stop_reason.type;
        if (reason === "requires_action") {
          throw new AgentFailure(
            "agent_requires_action",
            "Агент остановился в ожидании подтверждения инструмента",
          );
        }
        if (reason !== "end_turn" || !lastMessage) {
          throw new AgentFailure(`agent_${reason}`, "Агент не завершил анализ");
        }
        return lastMessage;
      }
    }
    throw new AgentFailure(
      "agent_stream_closed",
      "Связь с агентом прервалась до получения отчёта",
    );
  } catch (error) {
    if (deadline.aborted) {
      throw new AgentFailure(
        "agent_timeout",
        "Агент не успел завершить анализ",
        504,
      );
    }
    if (error instanceof AgentFailure) throw error;
    const status = error instanceof Anthropic.APIError
      ? error.status
      : undefined;
    const code = status ? `agent_${step}_${status}` : `agent_${step}`;
    throw new AgentFailure(
      code,
      "Не удалось получить результат анализа от агента",
    );
  } finally {
    controller.abort();
    const cleanup = { timeout: 4_000 };
    if (sessionId) {
      try {
        await client.beta.sessions.delete(sessionId, {}, cleanup);
      } catch {
        console.warn("analyze-print: не удалось удалить сессию агента");
      }
    }
    const deleted = await Promise.allSettled(
      fileIds.map((id) => client.beta.files.delete(id, {}, cleanup)),
    );
    if (deleted.some((result) => result.status === "rejected")) {
      console.warn("analyze-print: не удалось удалить загруженные изображения");
    }
  }
}

function parseAnalysis(raw: string) {
  let analysis;
  try {
    analysis = JSON.parse(raw);
  } catch {
    // Some turns include a short note before a fenced JSON report.
    const fenced = raw.match(/```(?:json)?\s*([\s\S]*?)```/i);
    try {
      analysis = JSON.parse(fenced?.[1] ?? "");
    } catch {
      throw new AgentFailure(
        "agent_invalid_report",
        "Агент прислал отчёт в неподдерживаемом формате",
      );
    }
  }
  if (
    !analysis ||
    typeof analysis.verdict !== "string" ||
    typeof analysis.score !== "number" ||
    analysis.score < 0 || analysis.score > 100 ||
    typeof analysis.summary !== "string" ||
    !Array.isArray(analysis.issues) ||
    !analysis.issues.every((issue: unknown) =>
      issue !== null && typeof issue === "object" &&
      ["type", "severity", "location", "description"].every((key) =>
        typeof (issue as Record<string, unknown>)[key] === "string"
      )
    ) ||
    !Array.isArray(analysis.recommendations) ||
    !analysis.recommendations.every((value: unknown) =>
      typeof value === "string"
    )
  ) {
    throw new AgentFailure(
      "agent_invalid_report",
      "Агент прислал неполный отчёт",
    );
  }
  return analysis;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response(null, {
      headers: {
        ...CORS_HEADERS,
        "Access-Control-Allow-Headers":
          "authorization, x-client-info, apikey, content-type",
      },
    });
  }

  let ref, cmp;
  try {
    const { refImage, cmpImage, refMediaType, cmpMediaType } = await req.json();
    ref = decodeImage(refImage, refMediaType, "reference");
    cmp = decodeImage(cmpImage, cmpMediaType, "print_photo");
  } catch {
    return Response.json(
      { error: "Нужны два корректных изображения JPEG, PNG, GIF или WebP" },
      { status: 400, headers: CORS_HEADERS },
    );
  }

  try {
    const raw = await analyzeWithAgent(ref, cmp, req.signal);
    return Response.json({ analysis: parseAnalysis(raw) }, {
      headers: CORS_HEADERS,
    });
  } catch (error) {
    const failure = error instanceof AgentFailure ? error : new AgentFailure(
      "agent_unknown",
      "Не удалось получить результат анализа от агента",
    );
    // Log only our diagnostic code, never the image payload or report.
    console.error("analyze-print:", failure.code);
    return Response.json(
      { error: failure.message, code: failure.code },
      { status: failure.status, headers: CORS_HEADERS },
    );
  }
});
