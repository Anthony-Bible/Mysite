<?php require('core/init.php'); ?>

<?php
//Create Topics Object
$topic = new Topic;

//Get category From URL
$category = isset($_GET['category']) ? requestId($_GET['category']) : null;

//Get user From URL
$user_id = isset($_GET['user']) ? requestId($_GET['user']) : null;

//Get Template & Assign Vars
$template = new Template('templates/topics.php');

//Assign Template Variables
if(isset($category)){
	$template->topics = $topic->getByCategory($category);
	$cat = $topic->getCategory($category);
	$template->title = $cat ? 'Posts In "'.htmlspecialchars($cat->name).'"' : 'No such category';
}

//Check For User Filter
if(isset($user_id)){
	$template->topics = $topic->getByUser($user_id);
	//$template->title = 'Posts By "'.$user->getUser($user_id)->username.'"';
}

//Check For Category Filter
if(!isset($category) && !isset($user_id)){
	$template->topics = $topic->getAllTopics();
}

$template->totalTopics = $topic->getTotalTopics();
$template->totalCategories = $topic->getTotalCategories();

//Display template
echo $template;