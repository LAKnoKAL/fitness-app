/** Codes the app switches on. Adding or renaming one is an API change: update openapi.yaml and the Swift client. */
export const HTTP_STATUS = {
  invalid_request: 400,
  unauthorized: 401,
  spend_limit: 402,
  not_found: 404,
  conflict: 409,
  too_large: 413,
  refused: 422,
  rate_limited: 429,
  internal_error: 500,
  not_configured: 501,
  malformed_output: 502,
  provider_unavailable: 503,
  timeout: 504,
} as const;

export type ErrorCode = keyof typeof HTTP_STATUS;

/**
 * The narrower cause behind each code. A fixed vocabulary, so a reason can be logged and sent to the app without
 * carrying any content along. openapi.yaml lists the same words.
 */
export const REASONS = {
  invalid_request: [
    "expected_json", "compressed_body", "invalid_json", "expected_object", "expected_list", "expected_text",
    "unknown_field", "unknown_parameter", "missing_field", "invalid_value", "nothing_to_analyse", "empty_text",
    "duplicate_input_id", "reserved_input_id", "images_not_supported", "not_base64", "not_a_jpeg", "damaged_image",
    "data_after_image", "unreadable_image_metadata", "image_has_location", "query_too_short", "query_not_accepted",
    "invalid_barcode",
  ],
  unauthorized: ["wrong_pairing_code", "missing_token", "invalid_token", "expired_token"],
  spend_limit: ["daily_limit", "provider_spend_limit"],
  not_found: ["no_such_route", "no_generic_food", "no_product", "store_internal_barcode"],
  conflict: ["request_id_reused"],
  too_large: [
    "body_bytes", "too_many_images", "image_bytes", "image_pixels", "too_many_texts", "text_too_long", "note_too_long",
    "query_too_long", "provider_payload_limit",
  ],
  refused: ["model_refusal", "content_filter", "provider_policy"],
  rate_limited: ["too_many_requests", "too_many_running", "provider_rate_limit", "source_limit"],
  internal_error: ["unexpected"],
  not_configured: [
    "food_analysis_off", "food_search_off", "product_lookup_off", "provider_rejected_key", "provider_refused_access",
    "provider_model_not_found", "source_rejected_key",
  ],
  malformed_output: [
    "unreadable_response", "unexpected_output_item", "cut_off", "not_json", "schema_violation", "request_id_mismatch",
    "mode_mismatch", "out_of_scope_with_candidates", "too_many_candidates", "too_many_items", "output_text_too_long",
    "control_characters", "negative_value", "value_out_of_range", "invalid_candidate_id", "duplicate_candidate_id",
    "unnamed_candidate", "unknown_evidence", "candidate_without_evidence", "range_not_ordered", "fraction_above_one",
    "fraction_applied_twice", "empty_package", "consumed_without_statement", "currency_not_recognised",
    "price_read_as_weight", "inconsistent_basis", "unit_does_not_fit", "unexpected_answer", "different_product",
  ],
  provider_unavailable: [
    "provider_unreachable", "provider_overloaded", "provider_rejected_request", "provider_did_not_finish",
    "source_unreachable", "source_error",
  ],
  timeout: ["provider_too_slow", "source_too_slow", "upload_interrupted", "cancelled"],
} as const satisfies Record<ErrorCode, readonly string[]>;

export type Reason<Code extends ErrorCode = ErrorCode> = (typeof REASONS)[Code][number];

export interface ErrorDetails {
  /** Where in the request the problem is, for example "inputs[0].data". Sent to the caller, never logged. */
  field?: string;
  retryAfterSeconds?: number;
}

export class ApiError<Code extends ErrorCode = ErrorCode> extends Error {
  readonly code: Code;
  readonly reason: Reason<Code>;
  readonly details: ErrorDetails;

  constructor(code: Code, reason: Reason<Code>, details: ErrorDetails = {}) {
    super(`${code}: ${reason}`);
    this.name = "ApiError";
    this.code = code;
    this.reason = reason;
    this.details = details;
  }

  get status(): number {
    return HTTP_STATUS[this.code];
  }

  toJSON() {
    const { field, retryAfterSeconds } = this.details;
    return {
      error: {
        code: this.code,
        reason: this.reason,
        ...(field === undefined ? {} : { field }),
        ...(retryAfterSeconds === undefined ? {} : { retry_after_seconds: retryAfterSeconds }),
      },
    };
  }
}
