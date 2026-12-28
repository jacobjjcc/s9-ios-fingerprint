/*
 * HakiosFingerprint ("Fingerprint" on the home screen, com.hakios.fingerprint) -- the Galaxy S9's fingerprint reader tried
 * with a finger on it: Start, each step as it goes well or not, a large sign when the reader feels a finger, and the log to copy.
 *
 * WHERE IT COMES FROM. The kernel does all of it (drivers/soc/exynos/hakios.exynos_tee.c). This application writes
 * kern.hakios.fptest and reads kern.hakios.fptest_status and _log four times a second (hakios.fptest.h). It says nothing of its
 * own about the reader: a kernel without those names shows "not in this kernel", and a step not reached shows as not reached.
 *
 * WHAT IT DOES. The test saves one finger, sealed by the phone's secure OS, and checks that the reader knows it again. The Touch ID
 * page in Settings (touchid_settings.m) and the lock screen use the same saved finger.
 *
 * BEFORE THE FIRST TEST it asks whether a proper S9 battery is fitted, every time it is started: the test may restart
 * the phone, and it is not to be run from a makeshift battery.
 *
 * THE SCREEN stays awake while a test runs. Leaving the application stops the test.
 *
 * -DFP_SIM builds it with a kernel made up in this file, for looking at it where there is no reader. A yellow banner
 * then says so, and the image never has that build.
 *
 * All UIKit by hand, as gps_app.m, which says why. ARC.
 */
#import <UIKit/UIKit.h>
#include <errno.h>
#include <string.h>
#include <sys/sysctl.h>
#include "../../drivers/soc/exynos/hakios.fptest.h"

/* ------------------------------------------------------------------------- the kernel */

#ifndef FP_SIM
static BOOL
fp_status(struct hakios_fptest_status *s)
{
	size_t size = sizeof(*s);

	memset(s, 0, sizeof(*s));
	return sysctlbyname("kern.hakios.fptest_status", s, &size, NULL, 0) == 0 && size == sizeof(*s) &&
	    s->version == FPTEST_VERSION && s->size == sizeof(*s);
}

/* 0 or errno */
static int
fp_ask(int what)
{
	return sysctlbyname("kern.hakios.fptest", NULL, NULL, &what, sizeof(what)) == 0 ? 0 : errno;
}

static NSString *
fp_log(void)
{
	NSMutableData *d = [NSMutableData dataWithLength:FPTEST_LOG + 1];
	size_t size = FPTEST_LOG;

	if (sysctlbyname("kern.hakios.fptest_log", d.mutableBytes, &size, NULL, 0) != 0)
		return @"";
	d.length = MIN(size, (size_t)FPTEST_LOG);
	/* (Latin-1: a log cut in the middle of anything is still text) */
	return [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding] ?: @"";
}
#else
#include "fingerprint_sim.h"
#endif

/* ------------------------------------------------------------------------------ words */

static const struct {
	const char *title, *failed;
} fp_steps[FPTEST_STEPS] = {
	[FPTEST_S_OS] = { "Samsung's secure software starts",
	    "Samsung's secure software did not start." },
	[FPTEST_S_POWER] = { "The reader has power",
	    "The reader could not be powered." },
	[FPTEST_S_DRIVER] = { "Its secure driver opens",
	    "Samsung's secure driver refused to open." },
	[FPTEST_S_APP] = { "Samsung's program for it opens",
	    "Samsung's program refused to open." },
	[FPTEST_S_TALK] = { "The program talks to the reader",
	    "Samsung's program did not accept the reader." },
	[FPTEST_S_PREPARE] = { "The reader is set up",
	    "Samsung's program could not set the reader up." },
	[FPTEST_S_QUIET] = { "It is quiet with no finger on it",
	    "The reader reports a finger when there is none, or would not look for one." },
	[FPTEST_S_TOUCH] = { "It feels your finger",
	    "The reader did not feel a finger in one minute." },
};

/* The kernel tells how far saving a finger is in its log's words only (hakios.exynos_tee.c). The number after the last `mark`, or -1. */
static int
fp_said(NSString *log, NSString *mark)
{
	NSRange at = [log rangeOfString:mark options:NSBackwardsSearch];

	return !log || at.location == NSNotFound ? -1 : [[log substringFromIndex:NSMaxRange(at)] intValue];
}

static BOOL
fp_step_in_test(int step, uint32_t test)
{
	(void)step;
	(void)test;
	return YES;
}

static NSString *
fp_step_title(int step, uint32_t test)
{
	(void)test;
	return @(fp_steps[step].title);
}

static int
fp_failed_step(const struct hakios_fptest_status *s)
{
	for (int i = 0; i < FPTEST_STEPS; i++)
		if (fp_step_in_test(i, s->test) && s->result[i] == FPTEST_FAILED)
			return i;
	return -1;
}

/* ---------------------------------------------------------------------- the large sign */

typedef enum { FP_SIGN_REST, FP_SIGN_WORK, FP_SIGN_TOUCH, FP_SIGN_FELT, FP_SIGN_FAILED } fp_sign_t;

@interface FPSignView : UIView
@property (nonatomic) fp_sign_t sign;
@end

@implementation FPSignView

- (instancetype)initWithFrame:(CGRect)f
{
	if ((self = [super initWithFrame:f])) {
		self.backgroundColor = [UIColor clearColor];
		self.contentMode = UIViewContentModeRedraw;
	}
	return self;
}

- (void)setSign:(fp_sign_t)sign
{
	if (_sign == sign)
		return;
	_sign = sign;
	[self setNeedsDisplay];
	[self.layer removeAllAnimations];
	if (sign == FP_SIGN_TOUCH) {
		CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
		a.fromValue = @1.0;
		a.toValue = @0.92;
		a.duration = 0.7;
		a.autoreverses = YES;
		a.repeatCount = HUGE_VALF;
		[self.layer addAnimation:a forKey:@"touch"];
	}
}

- (UIColor *)color
{
	switch (_sign) {
	case FP_SIGN_WORK:   return [UIColor systemOrangeColor];
	case FP_SIGN_TOUCH:  return [UIColor systemBlueColor];
	case FP_SIGN_FELT:   return [UIColor systemGreenColor];
	case FP_SIGN_FAILED: return [UIColor systemRedColor];
	default:             return [UIColor systemGrayColor];
	}
}

/* a disc with the ridges of a finger: arcs open at the bottom, the inner ones reaching further down */
- (void)drawRect:(CGRect)rect
{
	(void)rect;
	CGContextRef c = UIGraphicsGetCurrentContext();
	CGFloat R = MIN(self.bounds.size.width, self.bounds.size.height) / 2 - 2;
	CGPoint o = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
	CGFloat top = o.y - R * 0.13;            /* the arcs' own middle */
	UIColor *col = [self color];

	CGContextSetFillColorWithColor(c, _sign == FP_SIGN_FELT ? col.CGColor : [col colorWithAlphaComponent:0.16].CGColor);
	CGContextFillEllipseInRect(c, CGRectMake(o.x - R, o.y - R, 2 * R, 2 * R));
	CGContextSetStrokeColorWithColor(c, _sign == FP_SIGN_FELT ? [UIColor whiteColor].CGColor : col.CGColor);
	CGContextSetLineWidth(c, R * 0.065);
	CGContextSetLineCap(c, kCGLineCapRound);
	for (int i = 1; i <= 4; i++) {
		static const CGFloat legs[] = { 0.62, 0.56, 0.46, 0.31 };
		CGFloat r = R * 0.15 * i, leg = R * legs[i - 1];

		CGContextMoveToPoint(c, o.x - r, top + leg);
		CGContextAddLineToPoint(c, o.x - r, top);
		CGContextAddArc(c, o.x, top, r, M_PI, 0, 0);
		CGContextAddLineToPoint(c, o.x + r, top + leg);
		CGContextStrokePath(c);
	}
}

@end

/* ------------------------------------------------------------------ the view controller */

@interface FPController : UIViewController
- (void)leaveForeground;
@end

@implementation FPController {
	FPSignView *_sign;
	UILabel *_head, *_text;
	NSMutableArray<UILabel *> *_marks;
	NSMutableArray<UILabel *> *_names;
	NSMutableArray<UIView *> *_rows;
	UITextView *_logView;
	NSString *_logText, *_savedLog;
	UIButton *_start, *_copy, *_share;
	NSTimer *_timer;
	NSString *_refused;             /* why the last press of Start did nothing */
	BOOL _batteryAsked, _running, _haveKernel;
	uint32_t _touches;
}

- (UILabel *)label:(CGFloat)size weight:(UIFontWeight)wt color:(UIColor *)col
{
	UILabel *l = [[UILabel alloc] init];
	l.font = [UIFont systemFontOfSize:size weight:wt];
	l.textColor = col;
	l.numberOfLines = 0;
	return l;
}

- (UIView *)card:(UIView *)content
{
	UIView *card = [[UIView alloc] init];
	card.backgroundColor = [UIColor secondarySystemBackgroundColor];
	card.layer.cornerRadius = 14;
	content.translatesAutoresizingMaskIntoConstraints = NO;
	[card addSubview:content];
	[NSLayoutConstraint activateConstraints:@[
		[content.topAnchor constraintEqualToAnchor:card.topAnchor constant:10],
		[content.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-10],
		[content.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12],
		[content.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
	]];
	return card;
}

- (UIButton *)button:(NSString *)title size:(CGFloat)size action:(SEL)sel
{
	UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
	[b setTitle:title forState:UIControlStateNormal];
	b.titleLabel.font = [UIFont systemFontOfSize:size weight:UIFontWeightSemibold];
	[b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
	return b;
}

- (UIView *)stepsView
{
	UIStackView *v = [[UIStackView alloc] init];

	v.axis = UILayoutConstraintAxisVertical;
	v.spacing = 7;
	_marks = [NSMutableArray array];
	_names = [NSMutableArray array];
	_rows = [NSMutableArray array];
	for (int i = 0; i < FPTEST_STEPS; i++) {
		UILabel *mark = [self label:17 weight:UIFontWeightBold color:[UIColor tertiaryLabelColor]];
		UILabel *name = [self label:16 weight:UIFontWeightRegular color:[UIColor labelColor]];
		mark.textAlignment = NSTextAlignmentCenter;
		[mark.widthAnchor constraintEqualToConstant:24].active = YES;
		UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ mark, name ]];
		row.axis = UILayoutConstraintAxisHorizontal;
		row.spacing = 8;
		row.alignment = UIStackViewAlignmentFirstBaseline;
		[v addArrangedSubview:row];
		[_marks addObject:mark];
		[_names addObject:name];
		[_rows addObject:row];
	}
	return v;
}

- (UIView *)logCard
{
	_logView = [[UITextView alloc] init];
	_logView.editable = NO;
	_logView.font = [UIFont monospacedSystemFontOfSize:9 weight:UIFontWeightRegular];
	_logView.textColor = [UIColor labelColor];
	_logView.backgroundColor = [UIColor tertiarySystemBackgroundColor];
	_logView.layer.cornerRadius = 8;
	_logView.text = @"The log appears here when a test runs.";
	[_logView.heightAnchor constraintEqualToConstant:120].active = YES;
	_copy = [self button:@"Copy log" size:15 action:@selector(copyLog)];
	_share = [self button:@"Share log…" size:15 action:@selector(shareLog)];
	UIStackView *b = [[UIStackView alloc] initWithArrangedSubviews:@[ _copy, _share ]];
	b.axis = UILayoutConstraintAxisHorizontal;
	b.distribution = UIStackViewDistributionFillEqually;
	UIStackView *v = [[UIStackView alloc] initWithArrangedSubviews:@[ b, _logView ]];
	v.axis = UILayoutConstraintAxisVertical;
	v.spacing = 6;
	return [self card:v];
}

- (void)viewDidLoad
{
	[super viewDidLoad];
	self.view.backgroundColor = [UIColor systemBackgroundColor];

	_sign = [[FPSignView alloc] init];
	[_sign.heightAnchor constraintEqualToConstant:112].active = YES;
	_head = [self label:25 weight:UIFontWeightBold color:[UIColor labelColor]];
	_head.textAlignment = NSTextAlignmentCenter;
	_text = [self label:16 weight:UIFontWeightRegular color:[UIColor secondaryLabelColor]];
	_text.textAlignment = NSTextAlignmentCenter;
	[_text.heightAnchor constraintGreaterThanOrEqualToConstant:40].active = YES;   /* two lines: nothing below jumps */

	NSMutableArray *views = [NSMutableArray arrayWithObjects:_sign, _head, _text, [self card:[self stepsView]],
	    [self logCard], nil];
#ifdef FP_SIM
	UILabel *made = [self label:18 weight:UIFontWeightBlack color:[UIColor blackColor]];
	made.text = @"MADE-UP DATA, not the reader";
	made.textAlignment = NSTextAlignmentCenter;
	made.backgroundColor = [UIColor systemYellowColor];
	[views insertObject:made atIndex:0];
#endif
	UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:views];
	stack.axis = UILayoutConstraintAxisVertical;
	stack.spacing = 12;
	[stack setCustomSpacing:4 afterView:_head];
	stack.translatesAutoresizingMaskIntoConstraints = NO;
	UIScrollView *scroll = [[UIScrollView alloc] init];
	scroll.translatesAutoresizingMaskIntoConstraints = NO;
	scroll.alwaysBounceVertical = YES;
	[scroll addSubview:stack];
	[self.view addSubview:scroll];

	_start = [self button:@"Start test" size:22 action:@selector(pressStart)];
	[_start setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
	_start.layer.cornerRadius = 14;
	[_start.heightAnchor constraintEqualToConstant:58].active = YES;
	UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[ _start ]];
	buttons.axis = UILayoutConstraintAxisVertical;
	buttons.spacing = 6;
	buttons.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:buttons];

	UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
	[NSLayoutConstraint activateConstraints:@[
		[scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
		[scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
		[scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
		[scroll.bottomAnchor constraintEqualToAnchor:buttons.topAnchor constant:-8],
		[stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:14],
		[stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-14],
		[stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:16],
		[stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-16],
		[buttons.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
		[buttons.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
		[buttons.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8],
	]];

	__weak FPController *weakSelf = self;
	_timer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES
	    block:^(NSTimer *t) { (void)t; [weakSelf refresh]; }];
	[self refresh];
}

- (void)dealloc
{
	[_timer invalidate];
}

/* ---- what is on the screen */

- (void)sign:(fp_sign_t)sign head:(NSString *)head text:(NSString *)text
{
	_sign.sign = sign;
	if (![_head.text isEqualToString:head])
		_head.text = head;
	if (![_text.text isEqualToString:text])
		_text.text = text;
}

- (NSString *)code:(const struct hakios_fptest_status *)s
{
	int failed = fp_failed_step(s);

	if (failed >= 0 && failed < FPTEST_S_TALK && s->text[0])
		return [NSString stringWithFormat:@" The reason: %.*s (code 0x%x).", (int)strnlen(s->text, sizeof(s->text)), s->text,
		    s->code];
	return s->code ? [NSString stringWithFormat:@" Its code was 0x%x.", s->code] : @"";
}

- (void)verdict:(const struct hakios_fptest_status *)s
{
	int failed = fp_failed_step(s);
	NSString *restart = s->broken ? @" Restart the phone before you test again." : @"";

	if (s->state == FPTEST_RUNNING) {
		if (s->touch_ms_left && fp_said(_logText, @"NOW TOUCH IT WITH") >= 0)
			[self sign:s->touching ? FP_SIGN_FELT : FP_SIGN_TOUCH head:@"Saved. Now see if it knows you"
			    text:[NSString stringWithFormat:@"Touch it with the saved finger, then with another one. Recognised %d, not recognised %d.",
				(int)[_logText componentsSeparatedByString:@"RECOGNISED: THIS"].count - 1,
				(int)[_logText componentsSeparatedByString:@"NOT THE SAVED FINGER ("].count - 1]];
		else if (s->touch_ms_left)
			[self sign:s->touching ? FP_SIGN_FELT : FP_SIGN_TOUCH head:@"Saving your finger"
			    text:[NSString stringWithFormat:@"%d%% saved. Touch the reader on the back, lift, and touch it again, a little differently each time.",
				MAX(0, fp_said(_logText, @"SAVED SO FAR: "))]];
		else if (s->touching)
			[self sign:FP_SIGN_FELT head:@"It feels your finger!"
			    text:[NSString stringWithFormat:@"Felt %u time%s. Lift your finger and touch it again.", s->touches,
				s->touches == 1 ? "" : "s"]];
		else
			[self sign:FP_SIGN_WORK head:@"Keep your finger off" text:@"Setting the reader up. This can take two minutes."];
		return;
	}
	if (s->state == FPTEST_IDLE) {
		[self sign:FP_SIGN_REST head:@"Fingerprint test"
		    text:@"Saves one finger, then checks that the reader knows it again. It stays saved, and can unlock the phone: see Touch ID in Settings."];
		return;
	}
	int known = fp_said(_logText, @"RESULT: recognised "), saved = fp_said(_logText, @"SAVED SO FAR: ");
	if (known > 0)
		[self sign:FP_SIGN_FELT head:@"It knows your finger"
		    text:[NSString stringWithFormat:@"It recognised it %d time%s. It can unlock the phone: see Touch ID in Settings.%@", known,
			known == 1 ? "" : "s", restart]];
	else if (known == 0)
		[self sign:FP_SIGN_FAILED head:@"Saved, but not recognised"
		    text:[NSString stringWithFormat:@"Your finger was saved, but no touch after that was recognised.%@ Send me the log.", restart]];
	else if (s->touches || saved >= 0)
		[self sign:FP_SIGN_FELT head:@"The reader works"
		    text:[NSString stringWithFormat:@"It felt your finger %u time%s, but the finger wasn't saved (%d%%).%@ Send me the log.",
			s->touches, s->touches == 1 ? "" : "s", MAX(0, saved), restart]];
	else if (s->stopped && failed < 0)
		[self sign:FP_SIGN_REST head:@"Stopped" text:[@"The test ended before it was finished." stringByAppendingString:restart]];
	else
		[self sign:FP_SIGN_FAILED head:@"It didn't get all the way"
		    text:[NSString stringWithFormat:@"%s%@%@ Send me the log.", failed >= 0 ? fp_steps[failed].failed :
			"The test ended early.", [self code:s], restart]];
}

- (void)refresh
{
	struct hakios_fptest_status s;

	_haveKernel = fp_status(&s);
	_running = _haveKernel && s.state == FPTEST_RUNNING;
	for (int i = 0; i < FPTEST_STEPS; i++) {
		BOOL shown = fp_step_in_test(i, s.test);
		if (_rows[i].hidden == shown)
			_rows[i].hidden = !shown;
		_names[i].text = fp_step_title(i, s.test);
		switch (s.result[i]) {
		case FPTEST_OK:
			_marks[i].text = @"✓";
			_marks[i].textColor = [UIColor systemGreenColor];
			break;
		case FPTEST_FAILED:
			_marks[i].text = @"✕";
			_marks[i].textColor = [UIColor systemRedColor];
			break;
		case FPTEST_NOW:
			/* (a test that ended here says neither: it was stopped) */
			_marks[i].text = _running ? @"●" : @"–";
			_marks[i].textColor = _running ? [UIColor systemOrangeColor] : [UIColor tertiaryLabelColor];
			break;
		default:
			_marks[i].text = @"○";
			_marks[i].textColor = [UIColor tertiaryLabelColor];
		}
		_names[i].textColor = s.result[i] == FPTEST_NOT_RUN ? [UIColor secondaryLabelColor] : [UIColor labelColor];
	}
	if (!_haveKernel)
		[self sign:FP_SIGN_FAILED head:@"Not in this kernel"
		    text:@"This phone's boot image doesn't have the fingerprint test. Flash the boot image from the same zip as this app."];
	else if (_refused && !_running)
		[self sign:FP_SIGN_FAILED head:@"The test didn't start" text:_refused];
	else
		[self verdict:&s];
	if (_running && s.touches > _touches)
		[[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
	_touches = s.touches;

	BOOL can = _haveKernel && !s.broken;
	[_start setTitle:_running ? @"Stop" : s.state == FPTEST_ENDED ? @"Test again" : @"Start test" forState:UIControlStateNormal];
	_start.enabled = _running || can;
	_start.backgroundColor = _running ? [UIColor systemRedColor] : can ? [UIColor systemBlueColor] : [UIColor systemGrayColor];
	[UIApplication sharedApplication].idleTimerDisabled = _running;

	NSString *log = _haveKernel ? fp_log() : @"";
	if (log.length && ![log isEqualToString:_logText]) {
		_logText = log;
		if (!_logView.isDragging && !_logView.isDecelerating) {
			_logView.text = log;
			[_logView scrollRangeToVisible:NSMakeRange(log.length - 1, 1)];
		}
	}
	/* the kernel forgets its log in a restart: a test's is kept until the next one ends */
	if (_haveKernel && s.state == FPTEST_ENDED && log.length && ![log isEqualToString:_savedLog]) {
		_savedLog = log;
		[[NSUserDefaults standardUserDefaults] setObject:log forKey:@"lastLog"];
	}
	if (_haveKernel && s.state == FPTEST_IDLE && !_logText.length) {
		NSString *last = [[NSUserDefaults standardUserDefaults] stringForKey:@"lastLog"];

		if (last.length) {
			_logText = [@"(The last test, before the phone restarted)\n" stringByAppendingString:last];
			_logView.text = _logText;
		}
	}
	_copy.enabled = _share.enabled = _logText.length != 0;
}

/* ---- the buttons */

- (void)begin:(int)test
{
	int error = fp_ask(test);

	_refused = nil;
	if (error == EBUSY)
		_refused = @"Another test is still finishing. Wait a minute and try again.";
	else if (error == EPIPE)
		_refused = @"Samsung's software stopped answering. Restart the phone first.";
	else if (error)
		_refused = [NSString stringWithFormat:@"The kernel refused: %s (%d).", strerror(error), error];
	[self refresh];
}

- (void)confirm:(int)test
{
	if (_batteryAsked) {
		[self begin:test];
		return;
	}
	UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Is a proper S9 battery fitted?"
	    message:@"Don't run this with a taped-on, swollen or wrong battery.\n\nThe phone may restart by itself. Save what you're doing first."
	    preferredStyle:UIAlertControllerStyleAlert];
	[a addAction:[UIAlertAction actionWithTitle:@"Not yet" style:UIAlertActionStyleCancel handler:nil]];
	[a addAction:[UIAlertAction actionWithTitle:@"Yes, start" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
		(void)x;
		self->_batteryAsked = YES;
		[self begin:test];
	}]];
	[self presentViewController:a animated:YES completion:nil];
}

- (void)pressStart
{
	if (_running)
		(void)fp_ask(FPTEST_STOP);
	else
		[self confirm:FPTEST_READER];
}

- (void)leaveForeground
{
	if (_running)
		(void)fp_ask(FPTEST_STOP);
	[UIApplication sharedApplication].idleTimerDisabled = NO;
}

- (void)copyLog
{
	[UIPasteboard generalPasteboard].string = _logText;
	[_copy setTitle:@"Copied" forState:UIControlStateNormal];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(),
	    ^{ [self->_copy setTitle:@"Copy log" forState:UIControlStateNormal]; });
}

- (void)shareLog
{
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"fingerprint-test.txt"];

	if (![_logText writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil])
		return;
	UIActivityViewController *a = [[UIActivityViewController alloc]
	    initWithActivityItems:@[ [NSURL fileURLWithPath:path] ] applicationActivities:nil];
	a.popoverPresentationController.sourceView = _share;
	[self presentViewController:a animated:YES completion:nil];
}

@end

@interface FPDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation FPDelegate {
	FPController *_controller;
}

- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)o
{
	(void)app; (void)o;
	self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
	_controller = [[FPController alloc] init];
	self.window.rootViewController = _controller;
	[self.window makeKeyAndVisible];
	return YES;
}

- (BOOL)application:(UIApplication *)app openURL:(NSURL *)url options:(NSDictionary *)o
{
	(void)app; (void)url; (void)o;
	return YES;             /* hakiosfingerprint: only opens it. A test starts with a finger on the button */
}

- (void)applicationDidEnterBackground:(UIApplication *)app
{
	(void)app;
	[_controller leaveForeground];
}

- (void)applicationWillTerminate:(UIApplication *)app
{
	(void)app;
	[_controller leaveForeground];
}

@end

int
main(int argc, char **argv)
{
	@autoreleasepool {
		return UIApplicationMain(argc, argv, nil, NSStringFromClass([FPDelegate class]));
	}
}
