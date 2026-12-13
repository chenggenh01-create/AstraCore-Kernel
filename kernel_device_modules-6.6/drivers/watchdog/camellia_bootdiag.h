// SPDX-License-Identifier: GPL-2.0
/* Opt-in test05 Android boot diagnostics, scoped to the first two boot minutes. */
#include <linux/binfmts.h>
#include <linux/net.h>
#include <linux/stacktrace.h>
#include <linux/un.h>
#include <trace/events/sched.h>

struct cam_bootdiag {
	struct tracepoint *exec;
	struct tracepoint *exit;
	unsigned long until;
	atomic_t remaining;
};

static bool cam_diag_event(struct cam_bootdiag *diag, struct task_struct *p)
{
	return time_before(jiffies, diag->until) && task_ppid_nr(p) == 1 &&
		atomic_dec_if_positive(&diag->remaining) >= 0;
}

static void cam_exec(void *arg, struct task_struct *p, pid_t old_pid,
		     struct linux_binprm *bprm)
{
	if (cam_diag_event(arg, p))
		pr_info("cam05 exec pid=%d file=%.160s\n", p->tgid, bprm->filename);
}

static void cam_exit(void *arg, struct task_struct *p, bool group_dead)
{
	char comm[TASK_COMM_LEN];
	int code;

	if (!group_dead || !cam_diag_event(arg, p))
		return;
	code = READ_ONCE(p->signal->flags) & SIGNAL_GROUP_EXIT ?
		READ_ONCE(p->signal->group_exit_code) : READ_ONCE(p->group_leader->exit_code);
	get_task_comm(comm, p->group_leader);
	pr_info("cam05 exit pid=%d comm=%s status=%d signal=%d raw=%#x\n",
		p->tgid, comm, (code >> 8) & 255, code & 127, code);
}

static void cam_find_events(struct tracepoint *tp, void *arg)
{
	struct cam_bootdiag *diag = arg;

	if (!strcmp(tp->name, "sched_process_exec"))
		diag->exec = tp;
	else if (!strcmp(tp->name, "sched_process_exit"))
		diag->exit = tp;
}

static void cam_stop_events(void *arg)
{
	struct cam_bootdiag *diag = arg;

	if (diag->exec)
		tracepoint_probe_unregister(diag->exec, cam_exec, diag);
	if (diag->exit)
		tracepoint_probe_unregister(diag->exit, cam_exit, diag);
	if (diag->exec || diag->exit)
		tracepoint_synchronize_unregister();
	diag->exec = NULL;
	diag->exit = NULL;
}

static void cam_start_events(struct device *dev, struct cam_bootdiag *diag)
{
	check_trace_callback_type_sched_process_exec(cam_exec);
	check_trace_callback_type_sched_process_exit(cam_exit);
	diag->until = jiffies + 120 * HZ;
	atomic_set(&diag->remaining, 512);
	for_each_kernel_tracepoint(cam_find_events, diag);
	if (diag->exec && tracepoint_probe_register(diag->exec, cam_exec, diag))
		diag->exec = NULL;
	if (diag->exit && tracepoint_probe_register(diag->exit, cam_exit, diag))
		diag->exit = NULL;
	if (devm_add_action_or_reset(dev, cam_stop_events, diag))
		dev_warn(dev, "cam05 event registration failed\n");
	dev_info(dev, "cam05 exec=%d exit=%d\n", !!diag->exec, !!diag->exit);
}

static bool cam_service(const char *comm)
{
	return !strncmp(comm, "android.hardwar", 15) ||
		strstr(comm, "keystore") || strstr(comm, "keymint") ||
		strstr(comm, "keymaster") || strstr(comm, "teei") ||
		strstr(comm, "trustonic") || strstr(comm, "gatekeeper") ||
		!strcmp(comm, "vold") || !strcmp(comm, "init") ||
		!strcmp(comm, "servicemanager") || !strcmp(comm, "hwservicemanage");
}

static void cam_tasks(void)
{
	struct task_struct *p, *selected[40];
	unsigned int count = 0, shown = 0;
	char comm[TASK_COMM_LEN];

	rcu_read_lock();
	for_each_process(p) {
		if (p->flags & PF_KTHREAD)
			continue;
		get_task_comm(comm, p);
		if (shown++ < 160)
			pr_info("cam05 task pid=%d comm=%s state=%c threads=%d\n",
				p->tgid, comm, task_state_to_char(p), get_nr_threads(p));
		if (count < ARRAY_SIZE(selected) && cam_service(comm)) {
			get_task_struct(p);
			selected[count++] = p;
		}
	}
	rcu_read_unlock();
	while (count) {
		unsigned long frames[12];
		unsigned int nr, i;

		p = selected[--count];
		nr = stack_trace_save_tsk(p, frames, ARRAY_SIZE(frames), 0);
		for (i = 0; i < nr; i++)
			pr_info("cam05 wait pid=%d frame=%u %ps\n",
				p->tgid, i, (void *)frames[i]);
		put_task_struct(p);
	}
}

/* liblog logger_entry v4, native little-endian Android arm64. */
struct cam_log_entry {
	u16 len, hdr_size;
	s32 pid;
	u32 tid, sec, nsec, lid, uid;
};

static bool cam_log_tag(const char *tag)
{
	static const char * const names[] = {
		"keystore", "keymint", "keymaster", "teei", "trustonic",
		"vold", "init", "hwservicemanager", "linker", "libfscrypt",
		"gatekeeper", "androidruntime", "crash_dump", "debug", "libc",
	};
	unsigned int i;

	for (i = 0; i < ARRAY_SIZE(names); i++)
		if (!strncasecmp(tag, names[i], strlen(names[i])))
			return true;
	return false;
}

/* Request a finite logd snapshot. No credentials, policy or log buffers change. */
static size_t cam_logcat(char *dst, size_t avail)
{
	struct sockaddr_un addr = { .sun_family = AF_UNIX, .sun_path = "/dev/socket/logdr" };
	char cmd[] = "dumpAndClose lids=0,3,4";
	struct msghdr msg = { .msg_flags = MSG_NOSIGNAL | MSG_DONTWAIT };
	struct kvec vec = { .iov_base = cmd, .iov_len = sizeof(cmd) - 1 };
	struct socket *sock = NULL;
	struct cam_log_entry *entry;
	size_t used = 0;
	unsigned long until = jiffies + HZ;
	int ret, seen = 0, kept = 0;

	entry = kmalloc(SZ_8K, GFP_KERNEL);
	if (!entry)
		return scnprintf(dst, avail, "\ncam05 logdr allocation failed\n");
	ret = sock_create(AF_UNIX, SOCK_SEQPACKET, 0, &sock);
	if (ret)
		goto out;
	ret = kernel_connect(sock, (struct sockaddr_unsized *)&addr, sizeof(addr), O_NONBLOCK);
	if (ret)
		goto out;
	ret = kernel_sendmsg(sock, &msg, &vec, 1, vec.iov_len);
	if (ret != vec.iov_len)
		goto out;
	used = scnprintf(dst, avail, "\n--- cam05 Android logd ---\n");
	while (time_before(jiffies, until) && seen < 16384 && used + 1200 < avail) {
		char *tag, *text;
		size_t taglen, rem;

		vec = (struct kvec){ .iov_base = entry, .iov_len = SZ_8K - 1 };
		msg = (struct msghdr){};
		ret = kernel_recvmsg(sock, &msg, &vec, 1, vec.iov_len, MSG_DONTWAIT);
		if (ret == -EAGAIN) {
			usleep_range(3000, 5000);
			continue;
		}
		if (ret <= 0)
			break;
		seen++;
		if (ret < sizeof(*entry) || entry->hdr_size < sizeof(*entry) ||
		    entry->len < 3 || entry->hdr_size + entry->len != ret ||
		    (msg.msg_flags & MSG_TRUNC))
			continue;
		((char *)entry)[ret] = 0;
		tag = (char *)entry + entry->hdr_size + 1;
		rem = entry->len - 1;
		taglen = strnlen(tag, rem);
		if (taglen >= rem || taglen > 96 || !cam_log_tag(tag))
			continue;
		text = tag + taglen + 1;
		used += scnprintf(dst + used, avail - used, "%u.%03u pid=%d %s: %.1024s\n",
				  entry->sec, entry->nsec / 1000000, entry->pid, tag, text);
		kept++;
	}
out:
	if (sock)
		sock_release(sock);
	kfree(entry);
	return used + scnprintf(dst + used, avail - used,
				"\ncam05 logdr result=%d received=%d kept=%d\n", ret, seen, kept);
}
