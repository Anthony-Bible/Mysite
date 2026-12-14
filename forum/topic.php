<?php
require('core/init.php');

//Create Topic Object
$topic = new Topic;

//Get ID From URL (must be a positive integer; Postgres rejects id=abc)
$topic_id = requestId($_GET['id'] ?? null);
if($topic_id === null){
	redirect('index.php');
}

//Process Reply
if(isset($_POST['do_reply'])){
	if(!isLoggedIn()){
		redirect('topic.php?id='.$topic_id, 'Log in to reply', 'error');
	}
	//Create Data Array
	$data = array();
	$data['topic_id'] = $topic_id;
	$data['body'] = $_POST['body'];
	$data['user_id'] = getUser()['user_id'];

	//Create Validator Object
	$validate = new Validator;
	
	//Required Fields
	$field_array = array('body');
	
	if($validate->isRequired($field_array)){
		//Register User
		if($topic->reply($data)){
			redirect('topic.php?id='.$topic_id, 'Your reply has been posted', 'success');
		} else {
			redirect('topic.php?id='.$topic_id, 'Something went wrong with your reply', 'error');
		}
	} else {
		redirect('topic.php?id='.$topic_id, 'Your reply form is blank!', 'error');
	}
}

//Get Template & Assign Vars
$template = new Template('templates/topic.php');

//Assign Vars
$row = $topic->getTopic($topic_id);
if(!$row){
	redirect('index.php', 'That topic does not exist', 'error');
}
$template->topic = $row;
$template->replies = $topic->getReplies($topic_id);
$template->title = $row->title;

//Display template
echo $template;