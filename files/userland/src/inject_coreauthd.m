/* SPDX-License-Identifier: MIT-0 */
/*
 * inject_coreauthd.m: libhakios.coreauthd.dylib, inside coreauthd: Touch ID for applications, with the Galaxy S9's fingerprint reader.
 *
 * An application that asks for a finger (LocalAuthentication) gets iOS 16.5's own pop-up, the iPhone 8's: CoreAuthUI has it, and
 * MechTouchId.bundle runs it. Two parts of an iPhone that they need are not in this port, and are stood in for here, in this process:
 *
 *   BiometricKit   its daemon and the reader behind it. The class methods and the operations that coreauthd uses are replaced: there is
 *                  one Touch ID device, one finger is enrolled when the kernel has one saved, and a match operation is the kernel's
 *                  job FPTEST_MATCH (kern.hakios.fptest, hakios.fptest.h), written when the pop-up opens and ended with 0 when it goes.
 *   the Credential Manager (ACM), in the kernel and the Secure Enclave: which proof a policy needs, and whether a context has it.
 *                  Without it no LAContext can be made at all, so the sheet that asks for the passcode did not work either.
 *                  SharedUtils' performCommand() leads to acm_command(), which knows the two policies of applications.
 *
 * HOW MUCH IT IS WORTH. The answer is a yes or a no to the application that asked, and nothing more. It is kept in this process: the
 * key store and the keychain are told nothing, an item that needs a finger or the passcode for itself stays as it was, and no
 * Secure Enclave has signed anything. A context has the finger only when the kernel said FINGER_T_KNOWN to a run begun for it, and the
 * passcode only when the key store accepted it. Everything not known here is refused, as before.
 *
 * Boot-arguments: popup=0 leaves coreauthd alone, popup=2 writes down every question. touchid_demo=1 or 2: a reader made up in this file for a machine that has none: the
 * first touch, after 6 s, is another finger, the one after 10 s is right. touchid_demo=3: the passcode is due first; 4: only the other
 * finger comes. ARC.
 */
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <pthread.h>
#include <stdarg.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>
#include "../../drivers/soc/exynos/hakios.fptest.h"
#include "scion_bootline.h"

/* <mach/mach_vm.h>, which the iPhone SDK leaves out */
extern kern_return_t mach_vm_allocate(vm_map_t map, mach_vm_address_t *at, mach_vm_size_t size, int flags);
extern kern_return_t mach_vm_deallocate(vm_map_t map, mach_vm_address_t at, mach_vm_size_t size);
extern kern_return_t mach_vm_remap(vm_map_t map, mach_vm_address_t *at, mach_vm_size_t size, mach_vm_offset_t mask, int flags,
    vm_map_t from_map, mach_vm_address_t from, boolean_t copy, vm_prot_t *now, vm_prot_t *most, vm_inherit_t inheritance);
extern kern_return_t mach_vm_protect(vm_map_t map, mach_vm_address_t at, mach_vm_size_t size, boolean_t maximum, vm_prot_t protection);

#define FINGER_FILE             "/private/var/hakios-fp-finger"

__attribute__((format(printf, 1, 2))) static void
say(const char *format, ...)
{
	char text[300];
	va_list list;
	int fd, length;

	va_start(list, format);
	length = vsnprintf(text, sizeof(text), format, list);
	va_end(list);
	fd = open("/dev/console", O_WRONLY | O_NOCTTY);
	if (fd >= 0) {
		(void)write(fd, text, (size_t)MIN(length, (int)sizeof(text) - 1));
		close(fd);
	}
}

static bool talk;                               /* popup=2 */

/* ------------------------------------------------------------------------ the Credential Manager */

#define ACM_NOT_FOUND           (-2)            /* "ACM context not found." */
#define ACM_UNSUPPORTED         (-3)
#define ACM_FAILED              (-5)
#define ACM_ID                  16              /* a context's external form */

enum { ACM_CREATE = 0x24, ACM_CREATE_OLD = 1, ACM_DELETE = 2, ACM_VERIFY_POLICY = 3, ACM_REMOVE_TYPE = 9, ACM_WITH_ID_OLD = 0x12,
	ACM_CHECK_ID = 0x13, ACM_WITH_ID = 0x25 };

/* requirements, as SharedUtils reads them: type, state, priority, bytes that follow */
enum { ACM_R_PASSCODE = 1, ACM_R_BIOMETRY = 3, ACM_R_K_OF_N = 7 };
enum { ACM_S_OPEN = 1, ACM_S_SATISFIED = 2 };
#define ACM_BIOMETRY_BYTES      0x9c            /* flags, identities bound to it (none), and two numbers */

/* credentials that are taken out of a context by type: ModuleACM's table */
enum { ACM_C_PASSCODE = 1, ACM_C_PASSPHRASE = 2, ACM_C_BIOMETRY = 3 };

#define ACM_CONTEXTS            256

static struct acm_context {
	uint8_t id[ACM_ID];
	uint32_t number;                        /* 0: free */
	bool finger, passcode;
} acm_contexts[ACM_CONTEXTS];
static uint32_t acm_last;
static pthread_mutex_t acm_lock = PTHREAD_MUTEX_INITIALIZER;

/* with the lock held */
static struct acm_context *
acm_find(const void *id)
{
	for (int i = 0; id != NULL && i < ACM_CONTEXTS; i++) {
		if (acm_contexts[i].number != 0 && memcmp(acm_contexts[i].id, id, ACM_ID) == 0)
			return &acm_contexts[i];
	}
	return NULL;
}

static bool
acm_prove(NSData *id, bool finger, bool passcode)
{
	struct acm_context *c;

	pthread_mutex_lock(&acm_lock);
	c = id.length == ACM_ID ? acm_find(id.bytes) : NULL;
	if (c != NULL) {
		c->finger |= finger;
		c->passcode |= passcode;
	}
	pthread_mutex_unlock(&acm_lock);
	return c != NULL;
}

static size_t
acm_requirement(uint8_t *at, uint32_t type, bool satisfied, uint32_t bytes)
{
	const uint32_t head[4] = { type, satisfied ? ACM_S_SATISFIED : ACM_S_OPEN, 1, bytes };

	memset(at, 0, sizeof(head) + bytes);
	memcpy(at, head, sizeof(head));
	return sizeof(head) + bytes;
}

/* IN: the context, the policy's name with its 0, and what is asked about it (not needed). OUT: satisfied, and the requirement */
static int
acm_verify(const uint8_t *in, size_t length, uint8_t *out, size_t *room)
{
	const char *policy = (const char *)in + ACM_ID;
	uint8_t answer[4 + 0x18 + 0x10 + ACM_BIOMETRY_BYTES + 0x10 + 4];
	bool finger, passcode, either;
	struct acm_context *c;
	uint32_t yes;
	size_t n = 4;

	if (length <= ACM_ID || memchr(policy, 0, length - ACM_ID) == NULL || out == NULL || room == NULL)
		return ACM_UNSUPPORTED;
	pthread_mutex_lock(&acm_lock);
	c = acm_find(in);
	finger = c != NULL && c->finger;
	passcode = c != NULL && c->passcode;
	pthread_mutex_unlock(&acm_lock);
	if (c == NULL)
		return ACM_NOT_FOUND;
	either = finger || passcode;
	if (strcmp(policy, "DeviceOwnerAuthenticationWithBiometrics") == 0) {
		n += acm_requirement(answer + n, ACM_R_BIOMETRY, finger, ACM_BIOMETRY_BYTES);
		yes = finger;
	} else if (strcmp(policy, "DeviceOwnerAuthentication") == 0) {
		/* one of two: the 8 bytes a pointer has in memory are counted for each, the two follow */
		const uint32_t k_of_n[2] = { 1, 2 };

		(void)acm_requirement(answer + n, ACM_R_K_OF_N, either, 8 + 2 * 8);
		memcpy(answer + n + 0x10, k_of_n, sizeof(k_of_n));
		n += 0x18;
		n += acm_requirement(answer + n, ACM_R_BIOMETRY, finger, ACM_BIOMETRY_BYTES);
		n += acm_requirement(answer + n, ACM_R_PASSCODE, passcode, 4);
		yes = either;
	} else {
		say("hakios: coreauthd: the policy %.60s is not one we can answer\n", policy);
		return ACM_UNSUPPORTED;
	}
	if (*room < n)
		return ACM_FAILED;
	memcpy(answer, &yes, sizeof(yes));
	memcpy(out, answer, n);
	*room = n;
	return 0;
}

/* SharedUtils' performCommand(): what it would have sent to the kernel's AppleCredentialManager */
static int
acm_answer(const void *handle, uint32_t command, uint32_t flags, const void *in, size_t length, void *out, size_t *room)
{
	struct acm_context *c = NULL;
	uint8_t answer[0x15] = { 0 };
	const uint32_t one = 1;
	size_t need;
	int result = 0;

	(void)handle;
	(void)flags;
	switch (command) {
	case ACM_CREATE:
	case ACM_CREATE_OLD:
		need = command == ACM_CREATE ? 0x15 : 0x11;
		if (out == NULL || room == NULL || *room < need)
			return ACM_FAILED;
		pthread_mutex_lock(&acm_lock);
		for (int i = 0; i < ACM_CONTEXTS && c == NULL; i++) {
			if (acm_contexts[i].number == 0)
				c = &acm_contexts[i];
		}
		if (c != NULL) {
			memset(c, 0, sizeof(*c));
			arc4random_buf(c->id, sizeof(c->id));
			c->number = ++acm_last ? acm_last : ++acm_last;
			memcpy(answer, c->id, ACM_ID);
			memcpy(answer + ACM_ID + 1, &c->number, 4);
		}
		pthread_mutex_unlock(&acm_lock);
		if (c == NULL) {
			say("hakios: coreauthd: %d contexts are in use\n", ACM_CONTEXTS);
			return ACM_FAILED;
		}
		memcpy(out, answer, need);
		*room = need;
		return 0;
	case ACM_WITH_ID:
	case ACM_WITH_ID_OLD:
		need = command == ACM_WITH_ID ? 9 : 5;
		if (length != ACM_ID || out == NULL || room == NULL || *room < need)
			return ACM_FAILED;
		pthread_mutex_lock(&acm_lock);
		c = acm_find(in);
		if (c != NULL) {
			memcpy(answer, &one, 4);
			memcpy(answer + 5, &c->number, 4);
		}
		pthread_mutex_unlock(&acm_lock);
		memcpy(out, answer, need);
		*room = need;
		return 0;
	case ACM_DELETE:
	case ACM_CHECK_ID:
	case ACM_REMOVE_TYPE:
		if (length < ACM_ID)
			return ACM_UNSUPPORTED;
		pthread_mutex_lock(&acm_lock);
		c = acm_find(in);
		if (c == NULL) {
			result = ACM_NOT_FOUND;
		} else if (command == ACM_DELETE) {
			memset(c, 0, sizeof(*c));
		} else if (command == ACM_REMOVE_TYPE) {
			uint32_t type = 0;

			if (length >= ACM_ID + 4)
				memcpy(&type, (const uint8_t *)in + ACM_ID, 4);
			if (type == ACM_C_BIOMETRY || type == 0)
				c->finger = false;
			if (type == ACM_C_PASSCODE || type == ACM_C_PASSPHRASE || type == 0)
				c->passcode = false;
		}
		pthread_mutex_unlock(&acm_lock);
		return result;
	case ACM_VERIFY_POLICY:
		return acm_verify(in, length, out, room);
	default:
		return ACM_UNSUPPORTED;
	}
}

static void module_start(void);

static int
acm_command(const void *handle, uint32_t command, uint32_t flags, const void *in, size_t length, void *out, size_t *room)
{
	const int result = acm_answer(handle, command, flags, in, length, out, room);
	static dispatch_once_t once;

	if (command == ACM_CREATE || command == ACM_CREATE_OLD)
		dispatch_once(&once, ^{ module_start(); });

	if (talk) {
		uint32_t id = 0, more = 0, yes = 0;

		if (length >= 4)
			memcpy(&id, in, 4);
		if (length >= ACM_ID + 4)
			memcpy(&more, (const uint8_t *)in + ACM_ID, 4);
		if (command == ACM_VERIFY_POLICY && result == 0)
			memcpy(&yes, out, 4);
		say("hakios: coreauthd: ACM %#x, %zu bytes, context %08x, %#x: %d%s\n", command, length, id, more, result,
		    yes ? ", satisfied" : "");
	}
	return result;
}

static int
acm_ready(void)
{
	return 0;
}

/* FROM, in the shared cache, now begins with a jump to TO; the page becomes this process's own (as inject_files.c does) */
static bool
lead_here(uintptr_t from, const void *to)
{
	const mach_vm_address_t page = from & ~(mach_vm_address_t)vm_page_mask;
	const mach_vm_size_t size = (from + 16 > page + vm_page_size ? 2 : 1) * vm_page_size;
	struct { uint32_t code[2]; uint64_t to; } jump = { { 0x58000050 /* ldr x16, #8 */, 0xd61f0200 /* br x16 */ }, (uint64_t)to };
	mach_vm_address_t copy = 0, place = page;
	vm_prot_t now, most;
	kern_return_t kr = mach_vm_allocate(mach_task_self(), &copy, size, VM_FLAGS_ANYWHERE);

	if (kr == KERN_SUCCESS) {
		memcpy((void *)copy, (const void *)page, size);
		memcpy((void *)(copy + (from - page)), &jump, sizeof(jump));
		sys_icache_invalidate((void *)copy, size);
		kr = mach_vm_protect(mach_task_self(), copy, size, false, VM_PROT_READ | VM_PROT_EXECUTE);
		if (kr == KERN_SUCCESS)
			kr = mach_vm_remap(mach_task_self(), &place, size, 0, VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE, mach_task_self(), copy, false,
			    &now, &most, VM_INHERIT_COPY);
		mach_vm_deallocate(mach_task_self(), copy, size);
		sys_icache_invalidate((void *)from, sizeof(jump));
	}
	if (kr != KERN_SUCCESS)
		say("hakios: coreauthd: a page of code: %s\n", mach_error_string(kr));
	return kr == KERN_SUCCESS;
}

/*
 * SharedUtils of 20F66, iPhone10,3: init() and performCommand() of its copy of the ACM library have no names to look up; they stand at
 * these places seen from ACMContextCreate(). Both are left alone unless they begin as they do there.
 */
#define ACM_CREATE_AT           0x1b2b6d8acUL
#define ACM_INIT_AT             0x1b2b7d0ecUL
#define ACM_PERFORM_AT          0x1b2b6d4c4UL

static bool
acm_start(void)
{
	const uintptr_t create = (uintptr_t)dlsym(RTLD_DEFAULT, "ACMContextCreate");
	const uintptr_t init = create + ACM_INIT_AT - ACM_CREATE_AT, perform = create - (ACM_CREATE_AT - ACM_PERFORM_AT);

	/* sub sp, sp, #0x60 and sub sp, sp, #0xb0 */
	if (create == 0 || (create & 0xfff) != (ACM_CREATE_AT & 0xfff) || *(const uint32_t *)init != 0xd10183ff ||
	    *(const uint32_t *)perform != 0xd102c3ff) {
		say("hakios: coreauthd: this is not the SharedUtils we know; no Touch ID pop-up\n");
		return false;
	}
	return lead_here(init, (const void *)acm_ready) && lead_here(perform, (const void *)acm_command);
}

/* ------------------------------------------------------------------------------ the reader */

static int demo;
static bool finger_old_kernel;                  /* it has no FPTEST_MATCH: the passcode, always */

static NSDate *demo_began;

static bool
finger_status(struct hakios_finger_status *s)
{
	size_t size = sizeof(*s);

	memset(s, 0, sizeof(*s));
	if (demo) {
		const double t = demo_began ? -demo_began.timeIntervalSinceNow : 0;

		s->version = FINGER_VERSION;
		s->size = sizeof(*s);
		s->saved = 1;
		s->runs = 1;
		s->job = FPTEST_MATCH;
		s->judged = (t > 6) + (t > 10 && demo != 4);
		s->last_touch = s->judged == 0 ? FINGER_T_NONE : s->judged == 1 ? FINGER_T_NOT_KNOWN : FINGER_T_KNOWN;
		s->state = s->judged == 2 ? FPTEST_ENDED : FPTEST_RUNNING;
		s->result = s->judged == 2 ? FINGER_R_KNOWN : FINGER_R_NONE;
		return true;
	}
	return sysctlbyname("kern.hakios.finger_status", s, &size, NULL, 0) == 0 && size == sizeof(*s) && s->version == FINGER_VERSION &&
	    s->size == sizeof(*s);
}

/* 0 or errno */
static int
finger_ask(int what)
{
	if (demo) {
		if (demo == 3 && what == FPTEST_MATCH)
			return EPERM;
		demo_began = what == FPTEST_MATCH ? NSDate.date : nil;
		return 0;
	}
	return sysctlbyname("kern.hakios.fptest", NULL, NULL, &what, sizeof(what)) == 0 ? 0 : errno;
}

/* may the finger answer now, or is the passcode due first? A kernel that can't say: no */
static enum finger_may
finger_may(void)
{
	struct hakios_finger_unlock u;
	size_t size = sizeof(u);

	if (demo)
		return demo == 3 ? FINGER_M_FIRST : FINGER_M_YES;
	memset(&u, 0, sizeof(u));
	if (sysctlbyname("kern.hakios.finger_event", &u, &size, NULL, 0) != 0 || size != sizeof(u) || u.version != FINGER_UNLOCK_VERSION)
		return FINGER_M_OFF;
	return u.may == FINGER_M_NOT_LOCKED ? FINGER_M_YES : (enum finger_may)u.may;
}

/* Is there a finger that could answer? Not with the switch "iPhone Unlock" off: then the kernel doesn't look, and applications are told
 * that no finger is enrolled, so that they ask for the passcode at once. */
static bool
finger_enrolled(void)
{
	struct hakios_finger_status s;
	const enum finger_may may = finger_may();

	return !finger_old_kernel && finger_status(&s) && s.saved && may != FINGER_M_OFF && may != FINGER_M_NONE && may != FINGER_M_NO_PASSCODE;
}

static bool
finger_locked_out(void)
{
	const enum finger_may may = finger_may();

	return may == FINGER_M_FIRST || may == FINGER_M_NEW || may == FINGER_M_TOO_MANY || may == FINGER_M_TOO_LONG;
}

/* ---------------------------------------------------------------------------- BiometricKit */

@interface BKDeviceDescriptor : NSObject
+ (instancetype)deviceDescriptorForType:(long long)type;
@end
@interface BKDevice : NSObject
@property (retain) BKDeviceDescriptor *descriptor;
@end
@interface BKIdentity : NSObject
@property (retain) NSUUID *uuid;
@property unsigned int userID;
@property long long type;
@property (copy) NSString *name;
@property (retain) BKDevice *device;
@end
@interface BKMatchResultInfo : NSObject
@property (retain) BKIdentity *identity;
@property long long lockoutState;
@end
@interface BKMatchTouchIDOperation : NSObject
@property (weak) id delegate;
@property (copy) NSData *credentialSet;
@end
@interface NSObject (hakios_operation)
- (void)matchOperation:(id)operation matchedWithResult:(BKMatchResultInfo *)result;
- (void)operation:(id)operation stateChanged:(long long)state;
- (void)operation:(id)operation finishedWithReason:(long long)reason;
@end

#define TOUCH_ID                1               /* a device's type; an identity's is a finger, 1 too */
#define USER_MOBILE             501
#define STATE_RUNNING           2
#define ENDED_WELL              1
#define ENDED_FAILED            3
#define LOCKOUT_NONE            1               /* BKMatchResultInfo.lockoutState */
#define LOCKOUT_TOO_MANY        2
#define EXTENDED_TOO_MANY       1               /* extendedBioLockoutState: bits, 0 is none */

/* a bare object of a class of BiometricKit's: its init would look for the daemon */
static id
bare(const char *name)
{
	return class_createInstance(objc_getClass(name), 0);
}

static BKDevice *
the_device(void)
{
	static BKDevice *device;
	static dispatch_once_t once;

	dispatch_once(&once, ^{
		device = bare("BKDeviceTouchID");
		device.descriptor = [objc_getClass("BKDeviceDescriptor") deviceDescriptorForType:TOUCH_ID];
	});
	return device;
}

/* Another finger saved gives another number, and applications that keep it (evaluatedPolicyDomainState) ask for the password again. The
 * kernel writes the file, in its place, only when a finger is saved or forgotten: the time of that tells. */
static NSData *
finger_number(void)
{
	struct { uint32_t what; uint32_t zero; uint64_t inode; int64_t sec, nsec; } n = { 0x46503953 /* "S9PF" */, 0, 0, 0, 0 };
	struct stat st;

	if (stat(FINGER_FILE, &st) == 0) {
		n.inode = st.st_ino;
		n.sec = st.st_mtimespec.tv_sec;
		n.nsec = st.st_mtimespec.tv_nsec;
	}
	return [NSData dataWithBytes:&n length:sizeof(n)];
}

static NSArray *
the_identities(void)
{
	NSData *number = finger_number();
	uuid_t bytes;
	BKIdentity *i;

	if (!finger_enrolled())
		return @[];
	memcpy(bytes, (const uint8_t *)number.bytes + 8, 16);
	bytes[6] = (bytes[6] & 0x0f) | 0x40;
	bytes[8] = (bytes[8] & 0x3f) | 0x80;
	i = bare("BKIdentity");
	i.uuid = [[NSUUID alloc] initWithUUIDBytes:bytes];
	i.userID = USER_MOBILE;
	i.type = TOUCH_ID;
	i.name = @"Finger 1";
	i.device = the_device();
	return @[ i ];
}

/* one pop-up at a time has the reader. Everything below runs on finger_queue */
static dispatch_queue_t finger_queue;
static dispatch_source_t finger_timer;
static BKMatchTouchIDOperation *finger_for;     /* the operation that has it */
static bool finger_running;                     /* the kernel's job is begun and not known to have ended */
static uint32_t finger_run, finger_judged;
static int finger_tries, finger_wait;

static void
finger_done(void)
{
	if (finger_timer)
		dispatch_source_cancel(finger_timer);
	finger_timer = nil;
	finger_for = nil;
	if (finger_running)
		(void)finger_ask(FPTEST_STOP);
	finger_running = false;
}

static void
finger_result(long long lockout, BKIdentity *identity)
{
	BKMatchResultInfo *result = bare("BKMatchResultInfo");
	BKMatchTouchIDOperation *operation = finger_for;

	result.identity = identity;
	result.lockoutState = lockout;
	[operation.delegate matchOperation:operation matchedWithResult:result];
}

static void
finger_fail(const char *why, int number)
{
	BKMatchTouchIDOperation *operation = finger_for;

	say("hakios: coreauthd: the finger for the pop-up: %s (%d)\n", why, number);
	finger_done();
	[operation.delegate operation:operation finishedWithReason:ENDED_FAILED];
}

static void
finger_begin(void)
{
	struct hakios_finger_status s;
	const int error = finger_ask(FPTEST_MATCH);

	if (error == EBUSY && ++finger_tries < 20) {
		finger_wait = 5;                /* the lock screen's look for a finger, or a test, is just ending */
		return;
	}
	if (error == EINVAL)
		finger_old_kernel = true;
	if (error == EPERM || error == EINVAL) {
		finger_result(LOCKOUT_TOO_MANY, nil);
		finger_done();
		return;
	}
	if (error) {
		finger_fail("could not be begun", error);
		return;
	}
	finger_running = true;
	if (!finger_status(&s)) {
		finger_fail("no status", errno);
		return;
	}
	finger_run = s.runs;
	finger_judged = 0;
}

static void
finger_look(void)
{
	struct hakios_finger_status s;
	bool other;

	if (finger_for == nil)
		return;
	if (finger_wait > 0) {
		finger_wait--;
		return;
	}
	if (!finger_running) {
		finger_begin();
		return;
	}
	if (!finger_status(&s) || s.job != FPTEST_MATCH || s.runs != finger_run) {
		finger_running = false;         /* another's by now */
		finger_fail("another test has the reader", (int)s.job);
		return;
	}
	other = s.judged != finger_judged && s.last_touch == FINGER_T_NOT_KNOWN;
	finger_judged = s.judged;
	if (s.state != FPTEST_ENDED) {
		if (other)
			finger_result(LOCKOUT_NONE, nil);
		return;
	}
	finger_running = false;
	switch (s.result) {
	case FINGER_R_KNOWN: {
		BKMatchTouchIDOperation *operation = finger_for;
		BKIdentity *identity = [the_identities() firstObject];

		if (identity == nil || !acm_prove(operation.credentialSet, true, false)) {
			finger_fail("nobody waits for it", 0);
			break;
		}
		finger_result(LOCKOUT_NONE, identity);
		finger_done();
		[operation.delegate operation:operation finishedWithReason:ENDED_WELL];
		break;
	}
	case FINGER_R_NOT_KNOWN:
		finger_result(finger_locked_out() ? LOCKOUT_TOO_MANY : LOCKOUT_NONE, nil);
		if (finger_locked_out())
			finger_done();
		break;
	case FINGER_R_TIME_OUT:                 /* the pop-up is still there: look on */
		break;
	case FINGER_R_BROKEN:
		finger_fail("the phone has to be restarted", 0);
		break;
	default:
		if (++finger_tries >= 3)
			finger_fail("ended", (int)s.result);
		else
			finger_wait = 3;
		break;
	}
}

static void
finger_start(BKMatchTouchIDOperation *operation)
{
	dispatch_async(finger_queue, ^{
		finger_done();
		finger_for = operation;
		finger_tries = finger_wait = 0;
		[operation.delegate operation:operation stateChanged:STATE_RUNNING];
		finger_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, finger_queue);
		dispatch_source_set_timer(finger_timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 10, NSEC_PER_SEC / 50);
		dispatch_source_set_event_handler(finger_timer, ^{ finger_look(); });
		dispatch_resume(finger_timer);
	});
}

/* the methods in place of BiometricKit's */

static BOOL op_start_error(id self, SEL _cmd, NSError **error) { (void)_cmd; if (error) *error = nil; finger_start(self); return YES; }

static void
op_start_reply(id self, SEL _cmd, void (^reply)(BOOL, NSError *))
{
	(void)_cmd;
	finger_start(self);
	if (reply)
		reply(YES, nil);
}

static void
op_cancel(id self, SEL _cmd)
{
	(void)_cmd;
	dispatch_async(finger_queue, ^{
		if (finger_for == self)
			finger_done();
	});
}

static id
op_new(id self, SEL _cmd, NSError **error)
{
	(void)self;
	(void)_cmd;
	if (error)
		*error = nil;
	return bare("BKMatchTouchIDOperation");
}

static id none(id self, SEL _cmd, NSError **error) { (void)self; (void)_cmd; if (error) *error = nil; return nil; }

static id none_for(id self, SEL _cmd, unsigned int user, NSError **error) { (void)user; return none(self, _cmd, error); }

static id
manager_devices(id self, SEL _cmd, BOOL *failure)
{
	(void)self;
	(void)_cmd;
	if (failure)
		*failure = NO;
	return @[ [objc_getClass("BKDeviceDescriptor") deviceDescriptorForType:TOUCH_ID] ];
}

static id manager_devices_plain(id self, SEL _cmd) { return manager_devices(self, _cmd, NULL); }

static BOOL device_there(id self, SEL _cmd, BOOL *failure) { (void)self; (void)_cmd; if (failure) *failure = NO; return YES; }

static id
device_with(id self, SEL _cmd, BKDeviceDescriptor *descriptor, NSError **error)
{
	(void)self;
	(void)_cmd;
	(void)descriptor;
	if (error)
		*error = nil;
	return the_device();
}

static id identities(id self, SEL _cmd, NSError **error) { (void)self; (void)_cmd; if (error) *error = nil; return the_identities(); }

static id
identities_for(id self, SEL _cmd, unsigned int user, NSError **error)
{
	return user == USER_MOBILE || user == (unsigned int)-1 ? identities(self, _cmd, error) : @[];
}

static id
number_for(id self, SEL _cmd, unsigned int user, NSError **error)
{
	(void)self;
	(void)_cmd;
	(void)user;
	if (error)
		*error = nil;
	return finger_number();
}

static BOOL
extended_lockout(id self, SEL _cmd, long long *state, unsigned int user, NSError **error)
{
	(void)self;
	(void)_cmd;
	(void)user;
	if (error)
		*error = nil;
	*state = finger_locked_out() ? EXTENDED_TOO_MANY : 0;
	return YES;
}

static BOOL
plain_lockout(id self, SEL _cmd, long long *state, unsigned int user, NSError **error)
{
	(void)self;
	(void)_cmd;
	(void)user;
	if (error)
		*error = nil;
	*state = finger_locked_out() ? LOCKOUT_TOO_MANY : LOCKOUT_NONE;
	return YES;
}

/* ---- the passcode: the key store's yes is noted down for the context it was typed for */

static long long (*verify_password)(id, SEL, NSData *, NSData *, NSNumber *, long long, NSDictionary *);

static long long
my_verify_password(id self, SEL _cmd, NSData *password, NSData *context, NSNumber *user, long long policy, NSDictionary *options)
{
	const long long result = verify_password(self, _cmd, password, context, user, policy, options);

	if (result == 0 && password.length > 0) {
		const bool known = acm_prove(context, false, true);

		if (talk)
			say("hakios: coreauthd: the passcode is right; %sour context (%lu bytes)\n", known ? "" : "not for ",
			    (unsigned long)context.length);
	}
	return result;
}

/*
 * The sheet that asks for the passcode is CoreAuthUI's, a program of its own: it asks the key store there and says only that it was
 * right, over the connection that coreauthd gave to it alone.
 */
@interface NSObject (hakios_mechanism)
- (id)findMechanismWithEventIdentifier:(long long)event;
- (NSData *)externalizedContext;
@end
#define PROOF_PASSCODE          3               /* in what the sheet says */
#define EVENT_PASSCODE          2               /* the mechanism that opened it, MechanismPasscode */

static void (*ui_success)(id, SEL, NSDictionary *);

static void
my_ui_success(id self, SEL _cmd, NSDictionary *result)
{
	NSDictionary *proofs = [result isKindOfClass:NSDictionary.class] ? result[@"Result"] : nil;

	if ([proofs isKindOfClass:NSDictionary.class] && [proofs[@(PROOF_PASSCODE)] isEqual:@YES]) {
		id passcode = [self findMechanismWithEventIdentifier:EVENT_PASSCODE];
		NSData *context = [passcode respondsToSelector:@selector(externalizedContext)] ? [passcode externalizedContext] : nil;
		const bool known = acm_prove(context, false, true);

		if (talk || !known)
			say("hakios: coreauthd: the passcode was right in the window; %s\n", known ? "noted" : "no context for it");
	}
	ui_success(self, _cmd, result);
}

static bool
replace(const char *name, bool of_class, const char *selector, IMP with, IMP *was)
{
	Class c = objc_getClass(name);
	SEL s = sel_registerName(selector);
	Method m;

	if (c != Nil && of_class)
		c = object_getClass(c);
	m = c != Nil ? class_getInstanceMethod(c, s) : NULL;
	if (m == NULL) {
		say("hakios: coreauthd: no %s %s\n", name, selector);
		return false;
	}
	if (was != NULL)
		*was = method_getImplementation(m);
	class_replaceMethod(c, s, with, method_getTypeEncoding(m));
	return true;
}

/* ModuleACM.bundle is opened when the first question comes, and makes the first context */
static void
module_start(void)
{
	(void)replace("MechanismUI", false, "uiSuccessWithResult:", (IMP)my_ui_success, (IMP *)&ui_success);
}

__attribute__((constructor)) static void
coreauthd_start(void)
{
	static const struct { const char *name; bool of_class; const char *selector; IMP with; } table[] = {
		{ "BKDeviceManager", true, "availableDevicesWithFailure:", (IMP)manager_devices },
		{ "BKDeviceManager", true, "availableDevices", (IMP)manager_devices_plain },
		{ "BKDevice", true, "deviceWithDescriptor:error:", (IMP)device_with },
		{ "BKDeviceTouchID", true, "deviceAvailableWithFailure:", (IMP)device_there },
		{ "BKDeviceTouchID", false, "createMatchOperationWithError:", (IMP)op_new },
		{ "BKDeviceTouchID", false, "createPresenceDetectOperationWithError:", (IMP)none },
		{ "BKDevice", false, "identitiesWithError:", (IMP)identities },
		{ "BKDevice", false, "identitiesForUser:error:", (IMP)identities_for },
		{ "BKDevice", false, "identitiesDatabaseHashForUser:error:", (IMP)number_for },
		{ "BKDevice", false, "identitiesDatabaseUUIDForUser:error:", (IMP)none_for },
		{ "BKDevice", false, "extendedBioLockoutState:forUser:error:", (IMP)extended_lockout },
		{ "BKDevice", false, "bioLockoutState:forUser:error:", (IMP)plain_lockout },
		{ "BKDevice", false, "protectedConfigurationForUser:error:", (IMP)none_for },
		{ "BKDevice", false, "effectiveProtectedConfigurationForUser:error:", (IMP)none_for },
		{ "BKMatchTouchIDOperation", false, "startWithError:", (IMP)op_start_error },
		{ "BKMatchTouchIDOperation", false, "startWithReply:", (IMP)op_start_reply },
		{ "BKMatchTouchIDOperation", false, "cancel", (IMP)op_cancel },
	};

	@autoreleasepool {
		if (scion_boot_arg_is("popup", "0"))
			return;
		talk = scion_boot_arg_is("popup", "2");
		demo = (int)scion_boot_arg_number("touchid_demo", 0);
		finger_queue = dispatch_queue_create("com.hakios.coreauthd.finger", DISPATCH_QUEUE_SERIAL);
		if (dlopen("/System/Library/PrivateFrameworks/BiometricKit.framework/BiometricKit", RTLD_NOW) == NULL) {
			say("hakios: coreauthd: no BiometricKit; no Touch ID pop-up\n");
			return;
		}
		if (!replace("LAPasscodeHelper", false, "verifyPasswordUsingAKS:acmContext:userId:policy:options:", (IMP)my_verify_password,
		    (IMP *)&verify_password) || !acm_start())
			return;
		for (size_t i = 0; i < sizeof(table) / sizeof(table[0]); i++)
			(void)replace(table[i].name, table[i].of_class, table[i].selector, table[i].with, NULL);
		say("hakios: coreauthd: Touch ID for applications%s\n", demo ? " (a made-up reader)" : "");
	}
}
