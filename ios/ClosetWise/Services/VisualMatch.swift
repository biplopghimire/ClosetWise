import Foundation
import Supabase
import UIKit

/// Finds closet pieces that look like a product photo. The photo is embedded with Gemini (the
/// `gemini` Edge Function's `embed` action, the same model and size as closet photos), then
/// `match_items` runs a cosine search over the user's own item embeddings in pgvector.
///
/// Returns cosine similarity per item id, or an empty map when there's no photo, no account or
/// no connection; the purchase check then compares attributes alone.
enum VisualMatch {
    /// Enough to cover a whole closet: the engine decides what counts as a look-alike.
    static let matchCount = 200

    @MainActor
    static func scores(for product: WardrobeItem) async -> [UUID: Double] {
        guard let client = SupabaseService.client,
              let name = product.photo,
              let jpeg = ClosetStore.photo(name)?.resized(maxSide: 768).jpegData(compressionQuality: 0.8),
              await Cloud.shared.ensureSession() != nil
        else { return [:] }

        struct EmbedRequest: Encodable { let action = "embed"; let image_base64: String; let mime_type = "image/jpeg" }
        struct EmbedResponse: Decodable { let embedding: [Float]? }
        guard let response: EmbedResponse = try? await client.functions.invoke(
                  "gemini", options: SupabaseService.geminiOptions(body: EmbedRequest(image_base64: jpeg.base64EncodedString()))),
              let vector = response.embedding, vector.count == 768
        else { return [:] }

        // pgvector reads its text form, "[0.1,0.2,…]".
        struct MatchParams: Encodable { let query_embedding: String; let match_count: Int }
        struct Match: Decodable { let id: UUID; let similarity: Double }
        let text = "[" + vector.map { String($0) }.joined(separator: ",") + "]"
        guard let matches: [Match] = try? await client
            .rpc("match_items", params: MatchParams(query_embedding: text, match_count: matchCount))
            .execute().value
        else { return [:] }
        return Dictionary(matches.filter { $0.id != product.id }.map { ($0.id, $0.similarity) }, uniquingKeysWith: max)
    }
}
