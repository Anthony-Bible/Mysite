<?php
//Start Session
session_start();

//Include Configuration
require_once('config/config.php');

//Helper Function Files
require_once('helpers/system_helper.php');
require_once('helpers/format_helper.php');
require_once('helpers/db_helper.php');

//Autoload Classes
function librariesLoad($class_name){
	require_once('libraries/'.$class_name . '.php');
}

spl_autoload_register("librariesLoad");

// Any uncaught database error (unreachable, "too many connections" from the
// role's CONNECTION LIMIT) becomes a logged 503, never a stack trace.
set_exception_handler(function (Throwable $e) {
	error_log('[forum] ' . ($_SERVER['SCRIPT_NAME'] ?? '') . ' failed: ' . get_class($e) . ': ' . $e->getMessage());
	if ($e instanceof PDOException) {
		renderUnavailable();
		return;
	}
	if (!headers_sent()) {
		http_response_code(500);
	}
	echo 'Internal error.';
});
