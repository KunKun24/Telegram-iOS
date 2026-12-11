import Foundation

public enum AITranslationError: Error {
    case notConfigured
    case invalidEndpoint
    case invalidResponse
    case emptyResult
    case countMismatch(expected: Int, actual: Int)
    case http(status: Int, message: String)

    public var displayMessage: String {
        switch self {
        case .notConfigured:
            return "AI 翻译未配置"
        case .invalidEndpoint:
            return "接口地址无效"
        case .invalidResponse:
            return "接口返回格式异常"
        case .emptyResult:
            return "接口没有返回译文"
        case let .countMismatch(expected, actual):
            return "译文数量不匹配（期望 \(expected)，实际 \(actual)）"
        case let .http(status, message):
            if message.isEmpty {
                return "HTTP \(status)"
            }
            return "HTTP \(status)：\(message)"
        }
    }
}

/// 最小化的 OpenAI 兼容 / Anthropic Messages 客户端。
/// 一次请求翻译一批文本，要求模型返回 JSON 字符串数组，按顺序一一对应。
public final class AITranslationClient {
    public static let shared = AITranslationClient()

    private init() {
    }

    private func systemPrompt(fromLang: String, toLang: String) -> String {
        let source = fromLang.isEmpty ? "the source language" : AITranslationProviderDefaults.promptName(for: fromLang)
        let target = AITranslationProviderDefaults.promptName(for: toLang)
        return """
        You are a precise translation engine inside a chat app. Translate every input string from \(source) into \(target).
        Rules:
        1. Output ONLY a JSON array of strings, with exactly the same number of items and the same order as the input.
        2. Each output item must be the complete translation of the corresponding input item.
        3. Do not add explanations, notes, markdown fences, quotes or extra whitespace.
        4. Preserve emoji, numbers, URLs, @mentions, #hashtags and formatting placeholders exactly.
        5. If an input is already in \(target), return it unchanged.
        6. Never merge, split, reorder or omit items.
        """
    }

    public func translate(texts: [String], fromLang: String, toLang: String, configuration: AITranslationConfiguration, apiKey: String, completion: @escaping (Result<[String], AITranslationError>) -> Void) {
        guard !texts.isEmpty else {
            completion(.success([]))
            return
        }
        guard !configuration.endpoint.isEmpty, let url = URL(string: configuration.endpoint) else {
            completion(.failure(.invalidEndpoint))
            return
        }
        guard !configuration.model.isEmpty, !apiKey.isEmpty else {
            completion(.failure(.notConfigured))
            return
        }

        let system = self.systemPrompt(fromLang: fromLang, toLang: toLang)
        guard let payload = try? JSONSerialization.data(withJSONObject: texts, options: []), let userContent = String(data: payload, encoding: .utf8) else {
            completion(.failure(.invalidResponse))
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        var body: [String: Any] = [:]
        if configuration.provider.usesAnthropicAPI {
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body = [
                "model": configuration.model,
                "max_tokens": 8192,
                "temperature": 0.2,
                "system": system,
                "messages": [
                    ["role": "user", "content": userContent]
                ]
            ]
        } else {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            body = [
                "model": configuration.model,
                "temperature": 0.2,
                "stream": false,
                "messages": [
                    ["role": "system", "content": system],
                    ["role": "user", "content": userContent]
                ]
            ]
        }

        guard let httpBody = try? JSONSerialization.data(withJSONObject: body, options: []) else {
            completion(.failure(.invalidResponse))
            return
        }
        request.httpBody = httpBody

        let formatsAnthropic = configuration.provider.usesAnthropicAPI
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                completion(.failure(.http(status: 0, message: error.localizedDescription)))
                return
            }
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let data = data, !data.isEmpty else {
                completion(.failure(.invalidResponse))
                return
            }
            guard let json = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
                if statusCode != 200 {
                    completion(.failure(.http(status: statusCode, message: "")))
                } else {
                    completion(.failure(.invalidResponse))
                }
                return
            }

            if statusCode != 200 {
                var message = ""
                if let errorObject = json["error"] as? [String: Any], let text = errorObject["message"] as? String {
                    message = text
                } else if let text = json["message"] as? String {
                    message = text
                }
                completion(.failure(.http(status: statusCode, message: String(message.prefix(200)))))
                return
            }

            var content: String?
            if formatsAnthropic {
                if let blocks = json["content"] as? [[String: Any]] {
                    var pieces: [String] = []
                    for block in blocks {
                        if let text = block["text"] as? String {
                            pieces.append(text)
                        }
                    }
                    content = pieces.joined(separator: "\n")
                }
            } else if let choices = json["choices"] as? [[String: Any]], let first = choices.first, let message = first["message"] as? [String: Any], let text = message["content"] as? String {
                content = text
            }

            guard let raw = content else {
                completion(.failure(.invalidResponse))
                return
            }
            guard let strings = AITranslationClient.parseStringArray(from: raw) else {
                completion(.failure(.emptyResult))
                return
            }
            guard strings.count == texts.count else {
                completion(.failure(.countMismatch(expected: texts.count, actual: strings.count)))
                return
            }
            completion(.success(strings))
        }.resume()
    }

    /// 「测试连接」：把 Hello 翻成目标语言，验证模型与 Key 都能用。
    public func test(configuration: AITranslationConfiguration, apiKey: String, completion: @escaping (Result<String, AITranslationError>) -> Void) {
        self.translate(texts: ["Hello, this is a connection test."], fromLang: "en", toLang: "zh-Hans", configuration: configuration, apiKey: apiKey, completion: { result in
            switch result {
            case let .success(values):
                if let first = values.first {
                    completion(.success(first))
                } else {
                    completion(.failure(.emptyResult))
                }
            case let .failure(error):
                completion(.failure(error))
            }
        })
    }

    private static func parseStringArray(from text: String) -> [String]? {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.contains("```") {
            let lines = cleaned.split(separator: "\n", omittingEmptySubsequences: false)
            cleaned = lines.map { line -> String in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("```") {
                    return ""
                }
                return String(line)
            }.joined(separator: "\n")
        }
        guard let start = cleaned.firstIndex(of: "["), let end = cleaned.lastIndex(of: "]"), start < end else {
            return nil
        }
        let jsonText = String(cleaned[start...end])
        guard let data = jsonText.data(using: .utf8), let array = try? JSONSerialization.jsonObject(with: data, options: []) as? [Any] else {
            return nil
        }
        var result: [String] = []
        result.reserveCapacity(array.count)
        for item in array {
            if let string = item as? String {
                result.append(string)
            } else if let number = item as? NSNumber {
                result.append(number.stringValue)
            } else {
                return nil
            }
        }
        return result
    }
}
