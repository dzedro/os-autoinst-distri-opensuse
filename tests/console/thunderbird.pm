# SUSE's openQA tests
#
# Copyright SUSE LLC
# SPDX-License-Identifier: FSFAP

# Summary: MozillaThunderbird core packaging smoke test via Marionette
# Maintainer: QE Core <qe-core@suse.com>

use Mojo::Base 'consoletest';
use testapi;
use utils 'zypper_call';
use serial_terminal 'select_serial_terminal';
use python_version_utils 'get_python3_binary';
use version_utils qw(is_sle is_transactional);
use package_utils 'install_package';
use transactional 'reboot_on_changes';

sub run {
    select_serial_terminal;
    record_info('Install', 'Install MozillaThunderbird and source for testsuite');
    # looking for latest python3**-psutil e.g. python-311 because it's required on s390x
    my $latest_python = script_output(q(zypper se '/^python3[0-9][0-9]-psutil$/' | awk -F '|' '/python3[0-9][0-9]-psutil/ ) .
          q({ if (match($2, /python3[0-9][0-9]/)) print substr($2, RSTART, RLENGTH) }' | tail -n1));
    my $python_bin = get_python3_binary($latest_python);
    install_package("MozillaThunderbird $latest_python ${latest_python}-pip ${latest_python}-wheel ${latest_python}-psutil", trup_reboot => 1);
    my $version = get_var('VERSION');
    zypper_call("mr -e SLE-Product-SLES-$version-Source") if is_sle('16+');
    # add source repo from INCIDENT_REPO
    if (check_var('FLAVOR', 'Online-Updates-Staging') || check_var('FLAVOR', 'Online-Immutable-Updates-Staging')) {
        my @repos = split(/,/, get_var('INCIDENT_REPO', ''));
        while (my ($i, $repo) = each(@repos)) {
            chop $repo if $repo =~ /\/$/;
            zypper_call("ar -f $repo-Source/ TEST_${i}_Source");
        }
        zypper_call('--gpg-auto-import-keys ref') if check_var('FLAVOR', 'Online-Immutable-Updates-Staging');
    }
    zypper_call('-v si -D MozillaThunderbird');
    reboot_on_changes if is_transactional;
    zypper_call("mr -d SLE-Product-SLES-$version-Source") if is_sle('16+');
    script_run('rm -f /etc/zypp/repos.d/TEST_*_Source.repo') if check_var('FLAVOR', 'Online-Updates-Staging') || check_var('FLAVOR', 'Online-Immutable-Updates-Staging');
    my $tb_version = script_output('thunderbird --version');
    my ($tb_major) = $tb_version =~ /Thunderbird\s+(\d+)/;
    record_info('Thunderbird version', $tb_version);
    record_info('Python version', $latest_python);
    record_info('Prepare', 'Prepare test env, requirements etc.');
    assert_script_run('cd /usr/src/packages/SOURCES/');
    # the testsuite of Thunderbird lives in comm/, the Marionette harness itself in the Mozilla tree
    assert_script_run('tar -xf thunderbird-*.source.tar.xz -C /root --wildcards --no-wildcards-match-slash ' .
          '"*/testing/mozbase*" "*/testing/marionette*" "*/comm/testing/marionette*" "*/comm/mail/test/marionette*"');
    assert_script_run('cd /root/thunderbird-*/');
    assert_script_run("$python_bin -m venv --system-site-packages .venv && source .venv/bin/activate");
    assert_script_run('pip install --upgrade pip');
    assert_script_run('for p in testing/mozbase/* testing/marionette/*; do ' .
          'if [ -f "$p/setup.py" ] || [ -f "$p/pyproject.toml" ]; then pip install "$p"; fi; done', timeout => 300);
    # the harness finds the Thunderbird test preferences next to the installed Marionette driver
    my $driver_dir = script_output(q(python -c 'import marionette_driver, os; print(os.path.dirname(marionette_driver.__file__))'));
    assert_script_run("cp comm/testing/marionette/thunderbirdinstance.py $driver_dir");
    assert_script_run('export MOZ_HEADLESS_WIDTH=1024 MOZ_HEADLESS_HEIGHT=768');
    # Thunderbird 128 is the first version providing the upstream testsuite as a TOML manifest
    my $test_target = $tb_major < 128
      ? 'comm/testing/marionette/unit-tests.ini'
      : 'comm/testing/marionette/unit-tests.toml';
    my $cmd = "marionette --app thunderbird --headless --binary /usr/bin/thunderbird --log-xunit=results.xml --log-raw=marionette.log $test_target";
    record_info('Testsuite', 'Run upstream Marionette tests');
    assert_script_run($cmd, timeout => 1500);
    upload_logs('results.xml');
    parse_junit_log('results.xml');
}

sub post_fail_hook {
    my ($self) = @_;
    upload_logs('results.xml');
    upload_logs('marionette.log');
    parse_junit_log('results.xml');
    $self->SUPER::post_fail_hook;
}

1;
