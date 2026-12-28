/* SPDX-License-Identifier: MIT-0 */
/*
 * tools/exynos_tee_bio_test.c: drivers/soc/exynos/hakios.exynos_tee_bio.h on a computer, under the address and
 * undefined-behaviour sanitizers (tools/exynos-tee-bio-test.sh).
 *
 * What is checked:
 *   - the 36-byte TCI and the requests, byte for byte against the layouts in the header's comment;
 *   - what every opcode from 0 to 0xffff asks for, and that no wait is longer than FP_WAIT_MAX_MS;
 *   - the calibration's length check, on good answers, on bad ones and on 200,000 random ones, each held
 *     in exactly its own size on the heap so that the sanitizer stops any read past it;
 *   - the requests that save and recognise a finger and the gatekeeper's: every field, and nothing outside them;
 *   - the page tables of buffers from one byte to 16 MB, walked back as the secure OS would, to every page of the buffer; and
 *     those that must be refused.
 */
#include <stdio.h>
#include <stdlib.h>

#include "../drivers/soc/exynos/hakios.exynos_tee_bio.h"

static unsigned long checks, failures;

#define CHECK(cond, ...) do { checks++; if (!(cond)) { if (failures++ < 40) { printf("FAIL %s:%d: ", __FILE__, __LINE__); \
	printf(__VA_ARGS__); printf("\n"); } } } while (0)

static uint64_t rng = 0x2545f4914f6cdd1dull;

static uint64_t
next(void)
{
	rng ^= rng << 13;
	rng ^= rng >> 7;
	rng ^= rng << 17;
	return rng;
}

static void
layouts(void)
{
	static const uint8_t want[BIO_TCI_LEN] = { 1, 0, 0, 0, 0x78, 0x56, 0x34, 0x12, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		0xf0, 0xde, 0xbc, 0x9a };
	uint8_t *tci = malloc(BIO_TCI_LEN), *request = malloc(FP_IDENTIFY_BYTES);
	uint32_t code;

	memset(tci, 0xff, BIO_TCI_LEN);
	bio_tci(tci, 1, 0x12345678, 0x9abcdef0);
	CHECK(memcmp(tci, want, BIO_TCI_LEN) == 0, "the TCI");
	CHECK(!bio_answered(tci, 1, &code), "an untouched TCI taken for an answer");
	bio_put32(tci, 0x14, 1);
	bio_put32(tci, 0x20, 0x26);
	CHECK(bio_answered(tci, 1, &code) && code == 0x26, "an answer's code");
	CHECK(!bio_answered(tci, 5, &code), "another command's answer");

	memset(request, 0xff, FP_IDENTIFY_BYTES);
	fp_request(request, FP_IDENTIFY_BYTES, FP_CMD_IDENTIFY_INIT, 1);
	for (uint32_t i = 0; i < FP_IDENTIFY_BYTES; i++) {
		CHECK(request[i] == (i == 0 ? 5 : i == 8 ? 1 : 0), "identify init, byte %#x", i);
	}
	memset(request, 0xff, FP_IDENTIFY_BYTES);
	fp_request_type(request, FP_READER_ET510);
	CHECK(bio_get32(request, 0) == 0x10 && bio_get32(request, 4) == 4 && bio_get32(request, 8) == 0, "type check");
	free(tci);
	free(request);
}

static void
opcodes(void)
{
	uint32_t ms;

	for (uint32_t op = 0; op <= 0xffff; op++) {
		enum fp_step s = fp_step_of(op, ~0u, &ms), want = op == 0 ? FP_STEP_DONE : op == 3 || op == 4 ? FP_STEP_WAIT : op == 7 || op == 0x46 ?
		    FP_STEP_SLEEP : op == 8 ? FP_STEP_RESET : op == 9 || op == 0x3e ? FP_STEP_POWER : op == 5 || op == 6 || op == 0x33 ||
		    op == 0x3b || op == 0x3c || op == 0x3f || op == 0x44 || op == 0x47 ? FP_STEP_GO_ON : op == 0x29 ? FP_STEP_SLOW :
		    op == 0x2a ? FP_STEP_FAST : FP_STEP_UNKNOWN;

		CHECK(s == want, "opcode %#x: %d", op, s);
		CHECK(ms == FP_WAIT_MAX_MS, "opcode %#x: %u ms", op, ms);
		CHECK(fp_prepare_next(op, 2) == (op == 4 || op == 0x28 ? op : 2), "after %#x", op);
	}
	CHECK(fp_waits_for_finger(4, ~0u) && !fp_waits_for_finger(4, 250) && !fp_waits_for_finger(3, ~0u), "the wait for the finger");
	(void)fp_step_of(4, 250, &ms);
	CHECK(ms == 250, "250 ms");
}

static void
answers(void)
{
	uint8_t *a = calloc(1, FP_PREPARE_BYTES);

	CHECK(fp_calibration(a) == 0, "an empty calibration");
	bio_put32(a, FP_CALIBRATION_LEN, 0x1074);
	a[FP_CALIBRATION + 2] = 0x10;
	CHECK(fp_calibration(a) == 0x1074, "a whole calibration");
	bio_put32(a, FP_CALIBRATION_LEN, 0x1075);
	CHECK(fp_calibration(a) == 0, "a cut calibration");
	memset(a + FP_CALIBRATION, 0xff, 4);
	bio_put32(a, FP_CALIBRATION_LEN, 0x73);         /* 0x73 - 0x74 is the word: must not wrap into a match */
	CHECK(fp_calibration(a) == 0, "a length under the header's");
	bio_put32(a, FP_CALIBRATION_LEN, ~0u);
	CHECK(fp_calibration(a) == 0, "a length past the buffer");

	for (int i = 0; i < 200000; i++) {
		uint32_t n;

		for (uint32_t j = 0; j < 8; j++) {
			a[FP_CALIBRATION + (next() & 3)] = (uint8_t)next();
		}
		bio_put32(a, FP_CALIBRATION_LEN, (uint32_t)(next() >> (next() & 63)));
		n = fp_calibration(a);
		CHECK(n == 0 || (n >= 0x74 && n <= FP_CALIBRATION_MAX), "a calibration of %#x", n);
	}
	free(a);
}

#define SOME_FLAGS 0x4000000000074full
#define TABLES     16u
static uint32_t bad_page = ~0u;

/* the buffer's page i: scattered, never 0 */
static uint64_t
page_of(const void *context, uint32_t i)
{
	(void)context;
	return i == bad_page ? 0 : 0x880000000ull + (((uint64_t)i * 7919) % 65536) * TABLE_PAGE;
}

static uint64_t
address_of(const uint64_t *table)
{
	return (uint64_t)(uintptr_t)table;
}

/* Every byte of a request that is not in one of the fields named has to be 0 */
static void
only(const uint8_t *b, uint32_t size, const uint32_t fields[][2], unsigned count, const char *what)
{
	for (uint32_t i = 0; i < size; i++) {
		bool field = false;

		for (unsigned f = 0; f < count; f++) {
			field = field || (i >= fields[f][0] && i < fields[f][0] + fields[f][1]);
		}
		CHECK(field || b[i] == 0, "%s: byte %#x is %#x", what, i, b[i]);
	}
}

static void
saving(void)
{
	static const uint32_t enrol[][2] = { { 0, 1 }, { 8, 1 }, { 12, 6 }, { 0x10c, 1 }, { 0x110, 1 }, { 0x114, 5 } };
	static const uint32_t token_fields[][2] = { { 0, 1 }, { 4, 69 }, { 0x49, 1 } };
	static const uint32_t control[][2] = { { 0, 1 }, { 8, 1 }, { 12, 6 } };
	static const uint32_t begins[][2] = { { 0, 1 }, { 8, 1 }, { 0xfa10c, 1 } };
	static const uint32_t known[][2] = { { 0, 1 }, { 8, 1 }, { 12, 6 }, { 0x10c, 300 }, { 0x3d50c, 2 }, { 0x3d510, 40 }, { 0x3d910, 1 },
		{ 0x3d959, 5 } };
	uint8_t *b = malloc(FP_CONTROL_BYTES), *e = malloc(FP_ENROL_BYTES), *t = malloc(FP_TOKEN_BYTES), *i = malloc(FP_IDENTIFY_BYTES);
	uint8_t *g = malloc(GK_BUFFER), *c = malloc(GK_TCI_LEN), *a = calloc(1, 0x3d420), sealed[300], long_text[200];
	uint64_t challenge;

	memset(b, 0xff, FP_CONTROL_BYTES);
	fp_request_control(b, FP_OP_SAVING, "", 1);
	only(b, FP_CONTROL_BYTES, begins, 3, "saving begins");
	CHECK(b[0] == 0xc && b[8] == 0x16 && b[0xfa10c] == 1, "saving begins");
	fp_request_control(b, FP_OP_USER_ID, "User_0", 0);
	only(b, FP_CONTROL_BYTES, control, 3, "control");
	CHECK(b[0] == 0xc && b[8] == 0x2d && memcmp(b + 12, "User_0", 7) == 0, "control");
	memset(b + 12, 0, 8);
	for (uint32_t n = 0; n < 8; n++) {
		b[FP_CONTROL_OUT + n] = (uint8_t)(n + 1);
	}
	bio_put32(b, FP_CONTROL_OUT_LENGTH, 8);
	CHECK(fp_challenge(b, &challenge) && challenge == 0x0102030405060708ull, "the challenge %#llx", (unsigned long long)challenge);
	bio_put32(b, FP_CONTROL_OUT_LENGTH, 7);
	CHECK(!fp_challenge(b, &challenge), "a short challenge");
	memset(b + FP_CONTROL_OUT, 0, 8);
	bio_put32(b, FP_CONTROL_OUT_LENGTH, 8);
	CHECK(!fp_challenge(b, &challenge), "no challenge");

	memset(e, 0xff, FP_ENROL_BYTES);
	fp_request_enrol(e, 1, "User_0", 1, "/path");
	only(e, FP_ENROL_BYTES, enrol, 6, "enrol init");
	CHECK(e[0] == 2 && e[8] == 1 && e[0x10c] == 1 && e[0x110] == 7 && memcmp(e + 0x114, "/path", 6) == 0, "enrol init");
	memset(long_text, 'x', sizeof(long_text) - 1);
	long_text[sizeof(long_text) - 1] = 0;
	fp_request_enrol(e, 1, "User_0", 1, (const char *)long_text);
	CHECK(e[FP_ENROL_BYTES - 1] == 'x', "a long path");

	memset(sealed, 0x44, sizeof(sealed));
	memset(t, 0xff, FP_TOKEN_BYTES);
	fp_request_token(t, sealed);
	only(t, FP_TOKEN_BYTES, token_fields, 3, "the token");
	CHECK(t[0] == 0xd && t[4] == 0x44 && t[0x48] == 0x44 && t[0x49] == 1, "the token");

	memset(i, 0xff, FP_IDENTIFY_BYTES);
	fp_request_identify(i, 1, "User_0", "/path", sealed, 300, sealed, 40);
	only(i, FP_IDENTIFY_BYTES, known, 8, "identify init");
	CHECK(i[0] == 5 && bio_get32(i, 0x3d50c) == 300 && i[0x10c + 299] == 0x44 && i[0x3d910] == 40 && i[0x3d537] == 0x44, "identify init");
	fp_request_identify(i, 1, "User_0", (const char *)long_text, sealed, FP_TEMPLATE_MAX + 1, sealed, FP_IDENTIFY_ID_MAX + 1);
	CHECK(bio_get32(i, 0x3d50c) == 0 && bio_get32(i, 0x3d910) == 0 && i[FP_IDENTIFY_BYTES - 1] == 'x', "lengths too large");

	gk_request_enrol(c, g, 0x900000, 0, 5, sealed, 16);
	CHECK(c[0] == 1 && bio_get32(c, 0x14) == 0x900000 && bio_get32(c, 0x18) == 0 && bio_get32(c, 0x1c) == 0x900800 && bio_get32(c, 0x20) == 0 &&
	    bio_get32(c, 0x24) == 0x900c00 && bio_get32(c, 0x28) == 16 && c[0x30] == 5 && bio_get32(c, 0x38) == 0x901000 &&
	    bio_get32(c, 0x44) == 0x900400 && g[0xc0f] == 0x44 && g[0xc10] == 0, "the gatekeeper's enrol");
	gk_request_verify(c, g, 0x900000, 0, 5, sealed, 16, 0x0102030405060708ull, sealed, sealed);
	CHECK(c[0] == 2 && c[0x18] == 8 && c[0x1f] == 1 && bio_get32(c, 0x20) == 0x900000 && c[0x24] == 58 && bio_get32(c, 0x28) == 0x900800 &&
	    c[0x2c] == 16 && bio_get32(c, 0x38) == 0x900c00 && c[0x3c] == 69 && bio_get32(c, 0x48) == 0x900400, "the gatekeeper's verify");
	CHECK(g[57] == 0x44 && g[58] == 0 && g[0x400] == 0x44 && g[0x4d7] == 0x44 && g[0x4d8] == 0 && g[0x80f] == 0x44 && g[0xc00] == 0,
	    "the gatekeeper's buffer");

	bio_put32(a, FP_ENROL_LENGTH, 0x174);
	a[FP_ENROL_TEMPLATE + 2] = 1;
	CHECK(fp_template(a) == 0x174, "a whole template");
	bio_put32(a, FP_ENROL_LENGTH, 0x175);
	CHECK(fp_template(a) == 0, "a cut template");
	bio_put32(a, FP_ENROL_LENGTH, ~0u);
	CHECK(fp_template(a) == 0, "a template past the buffer");
	free(a);
	free(b);
	free(c);
	free(e);
	free(g);
	free(i);
	free(t);
}

static void
tables(void)
{
	static const uint32_t sizes[] = { 1, 4096, 4097, 35569, 0xff000, 1u << 20, (1u << 20) + 1, 8490357, 16u << 20 };
	struct bio_tables t = { aligned_alloc(4096, 4096), aligned_alloc(4096, 4096), aligned_alloc(4096, TABLES * 4096), TABLES };
	const uint64_t *table;
	uint32_t type;

	for (unsigned s = 0; s < sizeof(sizes) / sizeof(sizes[0]); s++) {
		uint32_t pages = (sizes[s] + 4095) / 4096, seen = 0;

		memset(t.top, 0xee, 4096);
		memset(t.list, 0xee, 4096);
		memset(t.tables, 0xee, TABLES * 4096);
		CHECK(bio_tables_fill(&t, pages, SOME_FLAGS, page_of, NULL, address_of, &type, &table), "%u bytes refused", sizes[s]);
		CHECK(type == (sizes[s] <= 1u << 20 ? 2 : 3), "%u bytes: type %u", sizes[s], type);
		for (uint32_t i = 0; i < 512; i++) {
			const uint64_t *l2;

			if (type == 2) {
				l2 = i == 0 ? table : NULL;
			} else {
				CHECK((table[0] & 0x40000000000fffull) == SOME_FLAGS && table[1] == 0, "the top entry");
				l2 = (const uint64_t *)(uintptr_t)((const uint64_t *)(uintptr_t)(table[0] & 0xfffffffff000ull))[i];
			}
			for (uint32_t j = 0; l2 != NULL && j < 512; j++) {
				if (l2[j] == 0) {
					continue;
				}
				CHECK(j < 256 && l2[j] == (page_of(NULL, i * 256 + j) | SOME_FLAGS), "%u bytes: entry %u of table %u", sizes[s], j, i);
				seen++;
			}
		}
		CHECK(seen == pages, "%u bytes: %u pages of %u", sizes[s], seen, pages);
	}
	CHECK(!bio_tables_fill(&t, 0, 0, page_of, NULL, address_of, &type, &table), "no pages");
	CHECK(!bio_tables_fill(&t, 4097, 0, page_of, NULL, address_of, &type, &table), "over 16 MB");
	bad_page = 700;
	CHECK(!bio_tables_fill(&t, 800, 0, page_of, NULL, address_of, &type, &table), "a page without an address");
	CHECK(bio_tables_fill(&t, 700, 0, page_of, NULL, address_of, &type, &table), "700 pages");
	free(t.top);
	free(t.list);
	free(t.tables);
}

int
main(void)
{
	layouts();
	opcodes();
	answers();
	saving();
	tables();
	printf("exynos_tee_bio_test: %lu checks, %lu failures\n", checks, failures);
	return failures != 0;
}
