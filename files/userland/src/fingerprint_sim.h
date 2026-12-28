/* A kernel made up for looking at fingerprint_app.m without a reader (-DFP_SIM): a test that goes well, then one that does not. */
#ifndef _FINGERPRINT_SIM_H_
#define _FINGERPRINT_SIM_H_
static NSDate *sim_began;
static int sim_test, sim_runs, sim_stopped;

static BOOL
fp_status(struct hakios_fptest_status *s)
{
	double t = sim_began ? -sim_began.timeIntervalSinceNow : 0;
	int at = (int)(t / 1.2), last = sim_runs % 3 == 2 ? FPTEST_S_PREPARE :
	    sim_runs % 3 == 0 && sim_runs ? FPTEST_S_OS : FPTEST_S_TOUCH;

	memset(s, 0, sizeof(*s));
	s->version = FPTEST_VERSION;
	s->size = sizeof(*s);
	s->test = (uint32_t)sim_test;
	s->runs = (uint32_t)sim_runs;
	if (!sim_began)
		return YES;
	s->state = FPTEST_RUNNING;
	for (int i = 0; i <= last && i <= at; i++)
		s->result[i] = i < at ? FPTEST_OK : FPTEST_NOW;
	if (last == FPTEST_S_TOUCH && at >= last) {
		double u = t - 1.2 * last;

		s->result[last] = u > 6 ? FPTEST_OK : FPTEST_NOW;
		s->touches = u > 6 ? (uint32_t)((u - 6) / 4) + 1 : 0;
		s->touching = u > 6 && (int)(u - 6) % 4 < 2;
		s->touch_ms_left = u < 60 ? (uint32_t)((60 - u) * 1000) : 0;
		if (u > 20)
			s->state = FPTEST_ENDED;
	} else if (at > last) {
		s->state = FPTEST_ENDED;
		if (last == FPTEST_S_PREPARE) {
			s->result[last] = FPTEST_FAILED;
			s->code = 0x26;
		} else if (last == FPTEST_S_OS) {
			s->result[last] = FPTEST_FAILED;
			s->code = 0x30;
			s->broken = 1;
			strlcpy(s->text, "it started, then gave no answer to the first command", sizeof(s->text));
		} else {
			strlcpy(s->text, "MADE-UP 1.0", sizeof(s->text));
		}
	}
	if (sim_stopped) {
		s->state = FPTEST_ENDED;
		s->stopped = 1;
		s->touching = s->touch_ms_left = 0;
	}
	return YES;
}

static int
fp_ask(int what)
{
	if (what == FPTEST_STOP) {
		sim_stopped = 1;
		return 0;
	}
	sim_test = what;
	sim_runs++;
	sim_stopped = 0;
	sim_began = [NSDate date];
	return 0;
}

static NSString *
fp_log(void)
{
	return sim_began ? [NSString stringWithFormat:@"made-up log, run %d\nno reader was asked anything\n", sim_runs] : @"";
}
#endif
